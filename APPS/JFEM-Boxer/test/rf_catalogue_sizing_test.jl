# julia --project=. APPS/JFEM-Boxer/test/rf_catalogue_sizing_test.jl OUTPUT_DIR [--guided] [--strengthened]
module RFCatalogueSizingTests
using LinearAlgebra, Test
import JSON
import OpenJFEM as N
import WingFEGen as W
BLAS.set_num_threads(1)
function stock(id, family; rule="choose_one", dimensions...)
    row=Dict{String,Any}("catalogue"=>"Fixture","entry_id"=>id,"family"=>family,
        "material_scope"=>"Fixture material","rule"=>rule)
    for (field,value) in dimensions
        row[string(field)]=value
    end
    row
end
solve(path)=N.solve_model(N.bdf_to_model(path))

@testset "Catalogue sizing with all-case FE replay" begin
    p=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>8.,"planform.aspect_ratio"=>2.,"planform.taper_ratio"=>1.,
        "planform.dihedral"=>0.,"planform.twist_tip"=>0.,"planform.sweep"=>0.,
        "airfoil.root"=>"NACA0015","airfoil.tip"=>"NACA0015",
        "box.rib_pitch"=>1.,"box.stringer_pitch"=>.12,"box.end_eta"=>1.,
        "properties.stringer_flange_width"=>0.,"properties.stringer_flange_thickness"=>0.,
        "properties.rib_stiffeners_enabled"=>false,
        "properties.t_skin_upper"=>.003,"properties.t_skin_lower"=>.003,
        "properties.t_spar_web"=>.004,"properties.t_rib_web"=>.005,
        "properties.stringer_height"=>.06,"properties.stringer_web_thickness"=>.0017,
        "mesh.elements_between_ribs"=>1,"mesh.elements_spar_height"=>1,
        "mesh.aero_chord_points"=>17,"airfoil.n_points"=>31,
        "loads.method"=>"vortex_lattice","loads.aircraft_mass"=>100.,
        "loads.maneuver_factor"=>1.,"loads.match_aircraft_lift"=>true,"loads.load_factor"=>1.,
        "loads.torque_y"=>0.,"loads.follower_forces"=>false,
        "aero.span_panels"=>4,"aero.chord_panels"=>2,"aero.speed"=>100.,"aero.alpha"=>2.,
        "aero.altitude"=>3000.,"fuel.enabled"=>false,"output.solution"=>"101"))
    p["loads.cases"]=Any[Dict("id"=>2,"label"=>"Negative","method"=>"vortex_lattice",
        "match_aircraft_lift"=>true,"aircraft_mass"=>100.,"maneuver_factor"=>-0.7)]
    m=W.build_model(first(W.normalize_params(p)))
    signature=W.sensitivity_model_signature(m)
    rows=[stock("B0","blade";height_mm=1000p["properties.stringer_height"],
                web_thickness_mm=1000p["properties.stringer_web_thickness"]),
          stock("C0","square_cap";side_mm=1000p["properties.spar_cap_side"]),
          stock("R","runout_connector";side_mm=1000p["properties.runout_side"],rule="fixed")]
    gauges=unique(v["value"] for v in W.rf_design_catalog(m)["variables"] if last(v["path"])=="thickness")
    for (i,t) in enumerate(sort(collect(gauges)))
        push!(rows,stock("G$i","sheet_or_plate";thickness_mm=1000t))
    end
    push!(rows,stock("Thicker","sheet_or_plate";thickness_mm=1100minimum(gauges)))
    b=W.rf_bind_catalogue(m,rows;material_scope="Fixture material")
    members=sort!([pid for (pid,loc) in b.locations if loc.initial=="G1"])
    @test length(members)>=2
    zones=Dict("shared"=>members[1:2])
    out=abspath(only(filter(a->!(a in ("--guided","--strengthened")),ARGS)))
    # Freeze all plate checks on their conservative bounds for this small
    # fixture. No candidate can select a more favorable Ritz approximation.
    bound_ids=String[]
    for (mode,panels) in (("skin_buckling",W.skin_buckling_payload(m)),
                          ("web",W.component_buckling_payload(m)["web_panels"]))
        for panel in panels
            get(panel,"applicable",true)===false && continue
            kind=mode=="web" ? panel["kind"]*"_buckling" : mode
            append!(bound_ids,["$kind:$(panel["key"]):$id:default" for id in (1,2)])
        end
    end
    strengthened_bounds="--strengthened" in ARGS
    ritz_refinements=strengthened_bounds ? 3 : 0
    spectral_budget=strengthened_bounds ? 96 : 0
    options=(;native=N,solve,case_ids=[1,2],equilibrate=true,bound_ids,strengthened_bounds,ritz_refinements,spectral_budget)
    @test_throws ArgumentError W.rf_catalogue_sizing(b,zones,out;options...,spectral_budget=true)
    @test_throws ArgumentError W.rf_catalogue_sizing(b,zones,out;options...,spectral_budget=2049)
    @test_throws ArgumentError W.rf_catalogue_sizing(b,zones,out;options...,ritz_refinements=7)
    @test_throws ArgumentError W.rf_catalogue_sizing(b,zones,out;options...,ritz_tolerance=NaN)
    @test_throws "static SOL101" W.rf_catalogue_sizing(
        merge(b,(;model=(;params=merge(m.params,Dict("output.solution"=>"103"))),)),zones,out;options...)
    modified=merge(b,(;model=(;params=deepcopy(b.model.params)),))
    modified.model.params["loads.cases"][1]["follower_forces"]=true
    @test_throws "follower forces in case 2" W.rf_catalogue_sizing(modified,zones,out;options...)
    modified.model.params["loads.cases"][1]["method"]="analytic"
    @test_throws "Case 2 needs vortex-lattice" W.rf_catalogue_sizing(modified,zones,out;options...)
    @test_throws ArgumentError W.rf_catalogue_sizing(b,merge(zones,Dict("repeated"=>members)),out;options...)
    @test_throws ArgumentError W.rf_catalogue_sizing(b,zones,out;options...,allowed=Dict("shared"=>["B0"]))
    r=W.rf_catalogue_sizing(b,zones,out;options...,initial=Dict("shared"=>"Thicker"),
        allowed=Dict("shared"=>["Thicker","G1"]))
    @test r.verified && r.complete && r.feasible
    @test r.evaluations==2 && r.choice["shared"]=="G1"
    @test r.mass_kg<first(r.trail).mass_kg
    @test W.sensitivity_model_signature(m)==signature
    @test isfile(joinpath(out,"catalogue_search.json"))
    @test_throws "empty catalogue run" W.rf_catalogue_sizing(b,zones,out;options...)
    for name in ("design_00001","design_00002","final_verification")
        for id in (1,2)
            @test isfile(joinpath(out,name,"case_$id","baseline.bdf"))
        end
        audit=JSON.parsefile(joinpath(out,name,"catalogue_check.json"))
        @test audit["strengthened_bounds"]==strengthened_bounds
        @test audit["ritz_refinements"]==ritz_refinements
        @test audit["spectral_budget"]==spectral_budget
        spath=joinpath(out,name,"spectral_plates.json")
        @test isfile(spath)==(spectral_budget>0 && name=="final_verification")
        if isfile(spath)
            report=JSON.parsefile(spath)
            @test report["checked"]==report["passed"]==length(bound_ids)>0
            @test Set(r["response_id"] for r in report["checks"])==Set(bound_ids)
        end
        @test isfile(joinpath(out,name,"ritz_levels.json"))==(ritz_refinements>0)
        @test length(audit["utilizations"])==audit["checks"]>0
        @test maximum(values(audit["utilizations"]))==audit["record"]["max_utilization"]
        details=JSON.parsefile(joinpath(out,name,"aeroelastic.json"))
        @test length(details)==2 && all(d->d["converged"],details)
    end
    if "--guided" in ARGS
        guided_dir=joinpath(out,"guided")
        prediction=W.rf_catalogue_sizing(b,zones,guided_dir;options...,guided=true,
            initial=Dict("shared"=>"Thicker"),allowed=Dict("shared"=>["Thicker","G1"]))
        @test prediction.guided && prediction.verified && prediction.feasible
        @test prediction.choice==r.choice
        @test prediction.mass_kg≈r.mass_kg
        @test prediction.max_utilization≈r.max_utilization
        @test prediction.linearizations>=1
        change=only(prediction.predictions)
        @test change.accepted && change.predicted_mass_kg≈r.mass_kg
        @test isfinite(change.predicted_peak) && change.actual_peak≈r.max_utilization
        screen=JSON.parsefile(joinpath(guided_dir,"design_00001","catalogue_screen.json"))
        @test screen["strengthened_bounds"]==strengthened_bounds
        @test screen["equilibrate"] && first(r.trail).critical_id in screen["response_ids"]
        @test maximum(screen["utilizations"])≈first(r.trail).max_utilization
        @test W.sensitivity_model_signature(m)==signature

        increment=W.rf_catalogue_mass_increment
        # Unit density and length isolate finite area changes. The two
        # dimensions of a blade move together, including their cross term.
        original=Dict("side"=>.012)
        next=Dict("side"=>.016)
        @test increment("square_cap","side",original,next,2*.012)≈.016^2-.012^2
        original=Dict("height"=>.060,"web_thickness"=>.0017)
        next=Dict("height"=>.065,"web_thickness"=>.0019)
        @test increment("blade","height",original,next,.0017)+
              increment("blade","web_thickness",original,next,.060)≈.065*.0019-.060*.0017
    end
end
end

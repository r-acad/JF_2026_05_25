# julia --project=. APPS/JFEM-Boxer/test/rf_catalogue_test.jl
module RFCatalogueTests
using Test, SHA
import JSON
import WingFEGen as W

function stock(id, family; rule="choose_one", dimensions...)
    row=Dict{String,Any}("catalogue"=>"Test-1","entry_id"=>id,"family"=>family,
        "material_scope"=>"Fixture material","rule"=>rule)
    for (field,value) in dimensions
        row[string(field)]=value
    end
    row
end

@testset "Strict single-material catalogue parsing" begin
    mktempdir() do directory
        file=joinpath(directory,"sample.csv")
        write(file,"\ufeffcatalogue,entry_id,family,material_scope,thickness_mm,rule,source\r\n"*
            "Test-1,THIN,sheet_or_plate,Base,2.1,choose_one,\"Fixture, \"\"A\"\"\"\r\n")
        c=W.rf_catalogue_entries(file)
        @test c.sha256==bytes2hex(sha256(read(file)))
        @test c.entries["THIN"].values["thickness"]≈0.0021
        @test c.entries["THIN"].source=="Fixture, \"A\""
        write(file,"family,family\nx,y\n")
        @test_throws ArgumentError W.rf_catalogue_entries(file)
        write(file,"a,b\n1,2,3\n")
        @test_throws ArgumentError W.rf_catalogue_entries(file)
    end
    thin=stock("THIN","sheet_or_plate";thickness_mm=1.8)
    @test_throws ArgumentError W.rf_catalogue_entries([thin,thin])
    @test_throws ArgumentError W.rf_catalogue_entries([thin,merge(thin,Dict("entry_id"=>"TWIN"))])
    for (field,value) in (("material_scope","Another"),("catalogue","Other"))
        @test_throws ArgumentError W.rf_catalogue_entries([thin,merge(thin,Dict("entry_id"=>"X",field=>value))])
    end
    @test_throws ArgumentError W.rf_catalogue_entries([stock("A","blade";height_mm=20.)])
    @test_throws ArgumentError W.rf_catalogue_entries([stock("A","square_cap";side_mm=10.,thickness_mm=1.)])
    @test_throws ArgumentError W.rf_catalogue_entries([stock("A","runout_connector";side_mm=2.)])
    @test_throws ArgumentError W.rf_catalogue_entries([stock("A","sheet_or_plate";thickness_m=.002)])
    @test_throws ArgumentError W.rf_catalogue_entries([stock("A","unknown")])
    for value in (0,-1.,NaN,Inf,true,"",nothing)
        @test_throws ArgumentError W.rf_catalogue_entries([stock("A","sheet_or_plate";thickness_mm=value)])
    end
end

@testset "Whole T sections, native PBARL dimensions and finite mass changes" begin
    tee(id,b,h,tf,tw)=stock(id,"t_stringer";flange_width_mm=b,height_mm=h,
        flange_thickness_mm=tf,web_thickness_mm=tw)
    original=tee("T0",18.,20.,1.5,1.5)
    mktempdir() do directory
        file=joinpath(directory,"sections.csv")
        write(file,"catalogue,entry_id,family,material_scope,thickness_mm,height_mm,web_thickness_mm,side_mm,flange_width_mm,flange_thickness_mm,rule\n"*
                   "Test-1,T0,t_stringer,Fixture material,,20,1.5,,18,1.5,choose_one\n"*
                   "Test-1,B0,blade,Fixture material,,20,1.5,,,,choose_one\n")
        parsed=W.rf_catalogue_entries(file)
        @test parsed.entries["T0"].values==W.rf_catalogue_entries([original]).entries["T0"].values
        @test length(parsed.entries["B0"].values)==2
    end
    for bad in (tee("T",1.5,20.,1.,1.5),tee("T",18.,2.,2.,1.5),tee("T",18.,20.,0.,1.5),
                stock("T","t_stringer";height_mm=20.,web_thickness_mm=1.5),
                stock("B","blade";height_mm=20.,web_thickness_mm=1.5,flange_width_mm=18.))
        @test_throws ArgumentError W.rf_catalogue_entries([bad])
    end
    @test_throws ArgumentError W.rf_catalogue_entries([original,tee("duplicate",18.,20.,1.5,1.5)])

    p=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>8.,"planform.aspect_ratio"=>2.,"planform.taper_ratio"=>1.,
        "planform.dihedral"=>0.,"planform.twist_tip"=>0.,"planform.sweep"=>0.,
        "airfoil.root"=>"NACA0015","airfoil.tip"=>"NACA0015",
        "box.rib_pitch"=>1.,"box.stringer_pitch"=>.12,"box.end_eta"=>1.,
        "stringers.model"=>"beam","properties.rib_stiffeners_enabled"=>false,
        "properties.stringer_flange_width"=>.018,"properties.stringer_height"=>.020,
        "properties.stringer_flange_thickness"=>.0015,"properties.stringer_web_thickness"=>.0015,
        "mesh.elements_between_ribs"=>1,"mesh.elements_spar_height"=>1,
        "mesh.aero_chord_points"=>17,"airfoil.n_points"=>31,"fuel.enabled"=>false))
    m=W.build_model(first(W.normalize_params(p)))
    rows=[original,tee("T1",18.,20.,5.,1.5),tee("T2",21.,22.,2.5,2.5),tee("small",17.,20.,1.5,1.5),
          stock("B0","blade";height_mm=20.,web_thickness_mm=1.5),
          stock("C0","square_cap";side_mm=1000p["properties.spar_cap_side"]),
          stock("R","runout_connector";side_mm=1000p["properties.runout_side"],rule="fixed")]
    gauges=unique(v["value"] for v in W.rf_design_catalog(m)["variables"] if last(v["path"])=="thickness")
    for (i,t) in enumerate(gauges)
        push!(rows,stock("G$i","sheet_or_plate";thickness_mm=1000t))
    end
    binding=W.rf_bind_catalogue(m,rows;material_scope="Fixture material")
    z=W.rf_catalogue_assignment(binding)
    pid=first(k for (k,v) in z if v=="T0")
    @test binding.locations[pid].family=="t_stringer"
    @test length(binding.locations[pid].indices)==4
    @test Set(W.rf_catalogue_choices(binding,pid))==Set(["T0","T1","T2"])
    # T1 has a smaller product of dimensions but a larger area than T2.
    @test W.rf_catalogue_neighbors(binding,pid)==["T2"]
    @test W.rf_catalogue_neighbors(binding,pid;entry="T2")==["T0","T1"]
    @test_throws ArgumentError W.rf_catalogue_model(binding,Dict(pid=>"B0"))
    @test_throws ArgumentError W.rf_catalogue_model(binding,Dict(pid=>"small"))
    changed=W.rf_catalogue_model(binding,Dict(pid=>"T2"))
    @test W.rf_catalogue_assignment(binding,changed)==merge(z,Dict(pid=>"T2"))
    actual=W.section_definition(changed.params,pid)
    @test actual["shape"]=="T"
    @test actual["dimensions_m"]≈[.021,.022,.0025,.0025]
    @test actual["area_m2"]≈.021*.0025+(.022-.0025)*.0025
    @test W.rf_catalogue_assignment(binding,m)==z

    length_m=sum(W.norm3(a.-b) for g in m.groups if g.pid==pid for e in 1:W.n_elements(g)
                 for (a,b) in (W.element_points(m,g,e),))
    k=length_m*W.bar_material_definition(m.params,pid)["rho"]
    function increment(from,to)
        a=binding.entries[from].values
        b=binding.entries[to].values
        partial=(a["flange_thickness"],a["web_thickness"],a["flange_width"]-a["web_thickness"],
                 a["height"]-a["flange_thickness"])
        sum(W.rf_catalogue_mass_increment("t_stringer",field,a,b,k*d)
            for (field,d) in zip(W.RF_CATALOGUE_FIELDS["t_stringer"],partial))
    end
    mass(model)=W.weights_payload(model;include_mass_properties=false)["totals"]["structure_mass_kg"]
    @test increment("T0","T2")≈mass(changed)-mass(m) rtol=1e-10
    @test increment("T2","T0")≈-increment("T0","T2")
    @test increment("T1","T2")≈k*(.00010125-.0001125)
end

@testset "Complete sections, original bounds and replay on a generated wing" begin
    file=joinpath(@__DIR__,"..","examples","CASA_212","CASA_212.wingfem.json")
    m=W.build_model(first(W.normalize_params(JSON.parsefile(file)["parameters"])))
    original=W.sensitivity_model_signature(m)
    # Construct synthetic stock from the shipped model. Only the complete
    # height/web pairs below are available, even though other pairs fit the bounds.
    p=m.params
    h=1000p["properties.stringer_height"]
    t=1000p["properties.stringer_web_thickness"]
    c=1000p["properties.spar_cap_side"]
    rows=[stock("B0","blade";height_mm=h,web_thickness_mm=t),
          stock("B1","blade";height_mm=1.1h,web_thickness_mm=1.2t),
          stock("C0","square_cap";side_mm=c),
          stock("C1","square_cap";side_mm=1.15c),
          stock("R","runout_connector";side_mm=1000p["properties.runout_side"],rule="fixed")]
    gauges=unique(v["value"] for v in W.rf_design_catalog(m)["variables"] if last(v["path"])=="thickness")
    for (i,gauge) in enumerate(sort(collect(gauges)))
        push!(rows,stock("G$i","sheet_or_plate";thickness_mm=1000gauge))
    end
    push!(rows,stock("Gbig","sheet_or_plate";thickness_mm=6000minimum(gauges)))
    scope="Fixture material"
    b=W.rf_bind_catalogue(m,rows;material_scope=scope)
    @test_throws ArgumentError W.rf_bind_catalogue(m,rows)
    @test length(b.locations)==length(unique(only(v["pids"]) for v in b.variables))
    @test sort(vcat([loc.indices for loc in values(b.locations)]...))==eachindex(b.variables)
    initial=W.rf_catalogue_assignment(b,m)
    @test initial==Dict(pid=>loc.initial for (pid,loc) in b.locations)
    blade=first(pid for (pid,loc) in b.locations if loc.family=="blade")
    cap=first(pid for (pid,loc) in b.locations if loc.family=="square_cap")
    gauge=first(pid for (pid,id) in initial if id=="G1")
    runout=W.PID_STRINGER_RUNOUT
    @test W.rf_catalogue_neighbors(b,blade)==["B1"]
    @test W.rf_catalogue_neighbors(b,blade;entry="B1")==["B0"]
    @test isempty(W.rf_catalogue_neighbors(b,runout))
    @test W.rf_catalogue_choices(b,runout)==["R"]
    @test isempty(W.rf_catalogue_choices(b,[blade,cap]))
    @test !("Gbig" in W.rf_catalogue_choices(b,gauge))
    @test_throws ArgumentError W.rf_catalogue_model(b,Dict(runout=>"C0"))
    @test_throws ArgumentError W.rf_catalogue_model(b,Dict(gauge=>"Gbig"))
    @test_throws ArgumentError W.rf_catalogue_model(b,Dict(-1=>"B1"))
    changed=Dict(blade=>"B1",cap=>"C1")
    candidate=W.rf_catalogue_model(b,changed)
    @test W.rf_catalogue_assignment(b,candidate)==merge(initial,changed)
    section=W.section_definition(candidate.params,blade)
    @test section["dimensions_m"]≈[1.2t,1.1h]./1000
    @test section["offset_y_m"]≈-1.1h/2000
    @test section["area_m2"]≈1.1h*1.2t/1e6
    @test W.section_definition(candidate.params,cap)["offset_y_m"]≈-1.15c/2000
    invalid=deepcopy(candidate.params)
    i=only(i for i in b.locations[blade].indices if last(b.variables[i]["path"])=="height")
    W.sensitivity_set!(invalid,b.variables[i],h/1000)
    @test_throws ArgumentError W.rf_catalogue_assignment(b,W.sensitivity_model(candidate,invalid))
    @test W.sensitivity_model_signature(m)==original
    @test W.rf_catalogue_assignment(b)==initial

    variable=b.variables[only(b.locations[gauge].indices)]
    limits=Dict(variable["id"]=>Dict("max"=>7minimum(gauges)))
    expanded=W.rf_bind_catalogue(m,rows;material_scope=scope,bounds=limits)
    @test "Gbig" in W.rf_catalogue_choices(expanded,gauge)
    wider=W.rf_catalogue_model(expanded,Dict(gauge=>"Gbig"))
    @test W.rf_catalogue_assignment(expanded,wider)[gauge]=="Gbig"
    @test_throws ArgumentError W.rf_catalogue_assignment(b,wider)
    @test_throws ArgumentError W.rf_bind_catalogue(m,rows;material_scope=scope,
        bounds=Dict(variable["id"]=>Dict("min"=>0.)))
end
end

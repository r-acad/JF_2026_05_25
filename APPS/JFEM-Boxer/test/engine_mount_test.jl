# julia --project=. APPS/JFEM-Boxer/test/engine_mount_test.jl
using Test, LinearAlgebra, OpenJFEM
include(joinpath(@__DIR__,"..","src","WingFEGen.jl"))
const W=WingFEGen
const P=OpenJFEM.ReferenceParser

@testset "Engine mount input rules and legacy settings" begin
    r=only(W.normalize_engines([Dict("name"=>"Old study")]))
    @test (r["mount_model"],r["mount_mass_kg"],r["aft_patch_nodes"])==("rigid",0.,1)
    @test r["aft_cap_length_m"]==0.
    for bad in (-1.,NaN,Inf,true,".1",nothing)
        @test_throws ArgumentError W.normalize_engines([Dict("aft_cap_length_m"=>bad)])
    end
    for (field,values) in (("aft_patch_nodes",(0,2,4,6,3.2,true)),("mount_model",("unknown",nothing,true)),
                           ("mount_mass_kg",(-1,NaN,Inf,true,2.0)))
        for value in values
            @test_throws ArgumentError W.normalize_engines([Dict(field=>value)])
        end
    end
    for key in W.ENGINE_MOUNT_POSITIVE,value in (0,-1.,NaN,Inf,false)
        @test_throws ArgumentError W.normalize_engines([Dict(key=>value)])
    end
end

@testset "Uniform aft pad on a nonuniform cap line" begin
    index=Dict((0,j,0)=>j+1 for j in 0:4)
    # GRID 6 is inserted by a physical kink splitter between regular rows.
    caps=(kind=:bar,name="SPAR_CAPS_P9",eids=1:5,conn=[1,2,2,6,6,3,3,4,4,5])
    path=W.engine_cap_path(index,(;ribs=[0,2,4]),[caps])
    @test path.ns==[1,2,6,3,4,5]
    @test path.stations==[1,4,6]
    @test path.ns[W.engine_pad_range(path,1)]==[1,2,6,3]
    @test_throws ArgumentError W.engine_cap_path(index,(;ribs=[0,2,4]),[])
    for direction in (1.,-1.)
        w(y,L)=W.engine_pad_weights(direction.*y,3,L,"pad")
        @test w([-2.,-1.,0.,1.,2.],2.)≈[0.,.25,.5,.25,0.]
        @test w([-2.,-1.,0.,1.,2.],1.)≈[0.,.125,.75,.125,0.]
        @test w([-2.,-1.,0.,1.,2.],4.)≈[.125,.25,.25,.25,.125]
        y=[1.,1.4,1.51,1.56,2.]
        p=w(y,.61)
        @test all(>(0),p)
        @test sum(p)≈1.
        @test dot(p,y)≈y[3]
        @test_throws ArgumentError w(y,1.1)
        @test_throws ArgumentError w(y,1e-18)
        @test_throws ArgumentError w([1.,2.,3.,3.,4.],.4)
        @test_throws ArgumentError w([1.,2.,3.,2.9,4.],.4)
    end
end

function check_mount_transfer(m,r,spiders)
    n=length(m.node_ids)
    ids=Dict(gid=>i for (i,gid) in enumerate(m.node_ids))
    xyz=permutedims(reshape(m.xyz,3,n))
    rotations=[Matrix{Float64}(I,3,3) for _ in 1:n]
    map=first(OpenJFEM.Solver.assemble_constraints(Dict("RBE3s"=>spiders),ids,xyz,rotations,Int[],Int[],Float64[]))
    @test length(map)==12
    for mount in r["mounts"]
        wing=mount["ref"];engine=mount["engine_node"]
        @test all(c->haskey(map,6(wing-1)+c)&&!haskey(map,6(engine-1)+c),1:6)
        # A spring wrench on the interpolated side must reach only this
        # patch, conserving all force and moment components about BASIC 0.
        for component in 1:6
            force=zeros(3);moment=zeros(3);wrench=zeros(6);wrench[component]=1.
            for (dof,weight) in map[6(wing-1)+component]
                node=(dof-1)÷6+1
                @test node in mount["nodes"]
                part=zeros(6);part[mod1(dof,6)]=weight
                force+=part[1:3]
                moment+=part[4:6]+cross(xyz[node,:],part[1:3])
            end
            @test force≈wrench[1:3] atol=1e-10
            @test moment≈wrench[4:6]+cross(xyz[engine,:],wrench[1:3]) atol=1e-10
        end
    end
end

function check_mount_deck(m,r,format)
    deck=sprint(io->W.write_engine_structure(IOContext(io,format=>true),m))
    cards=P.process_cards(readlines(IOBuffer(deck)))
    bushes=P.extract_cbush(cards["CBUSH"])
    properties=P.extract_pbush(cards["PBUSH"])
    masses=P.extract_conm2(cards["CONM2"])
    spiders=P.extract_rbe3(cards["RBE3"])
    format==:large_field&&check_mount_transfer(m,r,spiders)
    @test length(bushes)==length(spiders)==2
    @test length(masses)==3
    @test only(values(properties))["K"]==[fill(r["mount_k_translation"],3);fill(r["mount_k_rotation"],3)]
    @test masses[string(r["mass_eid"])]["GID"]==m.node_ids[r["cg_node"]]
    @test sum(mass["M"] for mass in values(masses))==r["mass_kg"]+r["mount_mass_kg"]
    for mount in r["mounts"]
        b=bushes[string(mount["bush_eid"])]
        @test b["PID"]==r["bush_pid"]&&b["CID"]==0&&b["G0"]==0
        @test b["GA"]==m.node_ids[mount["ref"]]
        @test b["GB"]==m.node_ids[mount["engine_node"]]
        spider=spiders[string(mount["eid"])]
        @test spider["REFGRID"]==b["GA"]&&spider["REFC"]==123456
        @test length(spider["WT_GROUPS"])==length(mount["weight_groups"])
        for (parsed,group) in zip(spider["WT_GROUPS"],mount["weight_groups"])
            @test parsed.grids==m.node_ids[group["nodes"]]
            @test parsed.comps==group["components"]
            @test parsed.wt≈group["weight"] rtol=2e-6
        end
        mass=masses[string(mount["mass_eid"])]
        @test (mass["GID"],mass["M"])==(b["GA"],r["mount_mass_kg"]/2)
        @test all(iszero,mass["I"])&&all(iszero,mass["X"])
    end
end

@testset "Elastic engine links, patch weights, deck and incremental regeneration" begin
    inputs=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>8.,"planform.aspect_ratio"=>8.,"planform.taper_ratio"=>.8,
        "airfoil.root"=>"NACA2412","airfoil.tip"=>"NACA2412","box.end_eta"=>.8,
        "box.rib_pitch"=>.75,"box.stringer_pitch"=>.12,"mesh.elements_between_ribs"=>1,
        "mesh.elements_between_stringers"=>2,"mesh.elements_spar_height"=>2,
        "airfoil.n_points"=>21,"mesh.aero_chord_points"=>11,"loads.method"=>"analytic",
        "loads.match_aircraft_lift"=>false,"loads.structure_inertia"=>false,"loads.lift_total"=>100.,
        "fuel.enabled"=>false,"output.solution"=>"101","engines.items"=>Any[]))
    params(rows...)=first(W.normalize_params(merge(deepcopy(inputs),Dict("engines.items"=>Any[rows...]))))
    row=Dict{String,Any}("name"=>"Inboard","mass"=>25.,"y"=>1.7,"x"=>.3,"length"=>1.1)
    legacy=W.build_model(params(row))
    initial=only(W.engine_records(legacy))
    @test [a["ref"] for a in initial["mounts"]]==initial["beam_nodes"][2:3]
    @test isempty(initial["bush_eids"])&&isempty(initial["mount_mass_eids"])
    @test length(W.engine_element_ids(legacy))==5
    @test !occursin("CBUSH",replace(sprint(io->W.write_engine_structure(io,legacy)),r"(?m)^\$.*"=>""))
    function updated(previous,rows...)
        quick=W.build_or_update_engines(previous,params(rows...))
        full=W.build_model(params(rows...))
        @test quick.grid===legacy.grid&&quick.groups===legacy.groups
        @test quick.xyz==full.xyz&&quick.node_keys==full.node_keys
        @test quick.aero_map==full.aero_map
        @test W.engine_structure_payload(quick)==W.engine_structure_payload(full)
        @test W.engine_connection_payload(quick)==W.engine_connection_payload(full)
        deck(m)=split(sprint(io->W.write_deck(IOContext(io,:full_precision=>true),m)),"BEGIN BULK")[end]
        @test deck(quick)==deck(full)
        @test allunique(W.engine_element_ids(quick))
        quick
    end
    elastic=merge(row,Dict{String,Any}("mount_model"=>"elastic","mount_mass_kg"=>6.,"mount_k_translation"=>2.5e7,
        "mount_k_rotation"=>3.5e5,"mount_force_allowable_N"=>1.5e5,"mount_moment_allowable_Nm"=>2.5e4))
    current=legacy
    for (count,xc) in ((3,.43),(5,0.),(5,1.))
        current=updated(current,merge(elastic,Dict{String,Any}("aft_patch_nodes"=>count,"aft_xc"=>xc)))
        r=only(W.engine_records(current));front,aft=r["mounts"]
        @test current.n_struct==legacy.n_struct+2
        @test r["cg_node"]==initial["cg_node"]&&r["mass_eid"]==initial["mass_eid"]
        @test length(W.engine_element_ids(current))==9
        @test [front["engine_node"],aft["engine_node"]]==r["beam_nodes"][2:3]
        @test [front["mass_eid"],aft["mass_eid"]]==r["mount_mass_eids"]
        @test [front["bush_eid"],aft["bush_eid"]]==r["bush_eids"]
        for m in r["mounts"]
            ref=m["ref"];node=m["engine_node"]
            @test ref!=node&&current.xyz[3ref-2:3ref]==current.xyz[3node-2:3node]
            @test !(ref in m["nodes"])&&!(node in m["nodes"])
        end
        @test allunique(aft["nodes"])&&length(aft["nodes"])==2+count
        @test aft["rib_node"] in aft["rib_nodes"]
        @test aft["weight_groups"][1]["weight"]==1.0&&aft["weight_groups"][1]["nodes"]==aft["cap_nodes"]
        @test aft["weight_groups"][2]["nodes"]==aft["rib_nodes"]&&aft["weight_groups"][2]["weight"]*count≈1.
        payload=W.engine_structure_payload(current)
        data=only(payload["engines"])["mounts"][2]
        @test data["rib_nodes"]==aft["rib_nodes"].-1
        @test data["engine_node"]==aft["engine_node"]-1&&data["ref"]==aft["ref"]-1
        choices=first.(payload["mount_ribs"][aft["rib"]]["candidates"])
        start=clamp(findfirst(==(data["rib_node"]),choices)-count÷2,1,length(choices)-count+1)
        @test data["rib_nodes"]==choices[start:start+count-1]
        layers=Dict(c["name"]=>c for c in W.engine_connection_payload(current))
        @test length(layers["ENGINE_MASSES"]["elements"])==3
        @test layers["ENGINE_MOUNTS"]["elements"][2]["nodes"]==[data["ref"],data["engine_node"]]
        for format in (:small_field,:large_field,:full_precision)
            check_mount_deck(current,r,format)
        end
    end
    @testset "An aft pad keeps its physical width on the existing mesh" begin
        pad=merge(elastic,Dict{String,Any}("aft_rib"=>3,"aft_cap_length_m"=>.25,"aft_patch_nodes"=>3))
        mp=updated(current,pad)
        r=only(W.engine_records(mp));aft=r["mounts"][2]
        @test r["aft_cap_length_m"]==.25
        @test allunique(aft["nodes"])
        @test length(aft["inboard_cap_nodes"])==length(aft["outboard_cap_nodes"])==3
        @test length(aft["cap_nodes"])==5
        props=first(W.engine_connection_payload(mp))["elements"][2]["properties"]
        @test props["Aft cap length (m)"]==.25
        @test all(>(1),aft["pad_variance_ratios"])
        @test [props["Inboard pad variance ratio"],props["Outboard pad variance ratio"]]==aft["pad_variance_ratios"]
        for (i,key) in enumerate(("inboard_cap_nodes","outboard_cap_nodes"))
            a,b,c=mp.xyz[3 .* aft[key] .- 1]
            # With one bar on each side of a symmetric contact, the weighted
            # second moment equals L times the sum of the two spans over 8.
            @test aft["pad_variance_ratios"][i]≈1.5*abs(c-a)/.25
        end
        trans=filter(g->g["components"]==123,aft["weight_groups"])
        @test sum(g["weight"]*length(g["nodes"]) for g in trans)≈3.
        @test all(g->g["weight"]>0,trans)
        @test vcat((g["nodes"] for g in trans)...)==aft["nodes"]
        payload=W.engine_structure_payload(mp)
        @test first.(payload["mount_ribs"][2]["lower_span"])==aft["inboard_cap_nodes"].-1
        @test last.(payload["mount_ribs"][4]["lower_span"])≈mp.xyz[3 .* aft["outboard_cap_nodes"] .- 1]
        for format in (:small_field,:large_field,:full_precision)
            check_mount_deck(mp,r,format)
        end
        # A patch starting at the front spar shares the central translation
        # with both cap pads when each bay contains a single bar.
        mc=updated(mp,merge(pad,Dict("aft_xc"=>0.,"aft_patch_nodes"=>1)))
        c=only(W.engine_records(mc))["mounts"][2]
        @test length(c["nodes"])==length(c["cap_nodes"])==5
        @test count(g->g["components"]==123&&c["rib_node"] in g["nodes"],c["weight_groups"])==1
        check_mount_deck(mc,only(W.engine_records(mc)),:large_field)
        for alt in (Dict("aft_rib"=>2),Dict("aft_cap_length_m"=>10.))
            @test_throws ArgumentError W.build_or_update_engines(mp,params(merge(pad,alt)))
        end
        rigid=updated(mp,merge(row,Dict("aft_rib"=>3,"aft_cap_length_m"=>.25)))
        @test only(W.engine_records(rigid))["mounts"][2]["cap_nodes"]==aft["cap_nodes"]
    end
    massless=merge(elastic,Dict("mount_mass_kg"=>0.))
    @test W.weights_payload(current)["totals"]["deck_mass_kg"]-W.weights_payload(legacy)["totals"]["deck_mass_kg"]≈6.
    @testset "Thrust stays on the engine. Mount inertia stays on the wing." begin
        for inertia in (false,true)
            p=merge(params(elastic),Dict{String,Any}("loads.structure_inertia"=>inertia,"loads.load_factor"=>1.25,
                "loads.fuel_accel_x"=>.2,"loads.fuel_accel_y"=>-.4,"loads.fuel_accel_z"=>-1.6,
                "loads.engine_thrust"=>Any[Dict("engine"=>"Inboard","thrust_n"=>200.)]))
            m=W.build_model(first(W.normalize_params(p)))
            r=only(W.engine_records(m));cg=m.node_ids[r["cg_node"]]
            accel=collect(W.structure_acceleration(m.params))
            @test all(iszero,accel)==!inertia
            expected=Dict(cg=>r["mass_kg"]*accel+[-250.,0.,0.])
            if inertia
                for link in r["mounts"]
                    expected[m.node_ids[link["ref"]]]=3*accel
                end
            end
            data=W.load_payload(W.aerodynamic_loads(m);model=m)
            stations=filter(s->s["target_kind"]=="engine_mass",data["force_stations"])
            @test length(stations)==length(expected)
            @test isnothing(only(filter(s->s["gid"]==cg,stations))["target_rbe3_eid"])
            for s in stations
                @test !s["follower_forces"]
                @test m.node_ids[s["node_index"]+1]==s["gid"]
                @test s["force"]≈expected[s["gid"]]
                if s["gid"]!=cg
                    link=only(filter(a->m.node_ids[a["ref"]]==s["gid"],r["mounts"]))
                    @test s["target_rbe3_eid"]==link["eid"]
                end
            end
            deck=sprint(io->W.write_deck(IOContext(io,:full_precision=>true),m))
            bulk=last(split(deck,"BEGIN BULK"))
            cards=P.process_cards(readlines(IOBuffer(bulk)))
            forces=P.extract_loads(cards["FORCE"])
            if !inertia
                @test all(c->c["GID"] ∉ [m.node_ids[a["ref"]] for a in r["mounts"]],forces)
            end
            for (gid,force) in expected
                applied=filter(c->c["GID"]==gid,forces)
                @test sum(c["Mag"].*c["Dir"] for c in applied)≈force rtol=1e-6
                @test all(c->!haskey(c,"FLLW"),applied)
            end
        end
    end
    both=updated(current,massless,merge(row,Dict("name"=>"Outboard","y"=>2.5)))
    @test length(W.engine_element_ids(both))==12
    @test isempty(first(W.engine_records(both))["mount_mass_eids"])
    @test W.engine_structure_payload(updated(both,row))==W.engine_structure_payload(legacy)
    @test isempty(W.engine_element_ids(updated(both)))
end

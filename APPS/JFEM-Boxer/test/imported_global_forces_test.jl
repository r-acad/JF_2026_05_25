# Run with julia --project=. APPS/JFEM-Boxer/test/imported_global_forces_test.jl
using Test, LinearAlgebra
import OpenJFEM
const IMPORT_REPO=normpath(joinpath(@__DIR__,"..","..",".."))
include(joinpath(@__DIR__,"..","src","reference_import_native_runtime.jl"))
include(joinpath(@__DIR__,"..","src","reference_import_runtime.jl"))
const N=ImportNative
const W=WingFEGen

function force_cases(control,loads;sol=101,numerical=false,metadata=false,full=false)
    text="""
SOL $sol
CEND
$control
BEGIN BULK
GRID,11,,0.,0.,0.
GRID,22,,2.,0.,0.
GRID,33,,2.,1.,0.
GRID,44,,0.,1.,0.
CORD2R,8,0,0.,0.,0.,0.,0.,1.
+,0.,1.,0.
MAT1,1,7.0E10,,.3,0.
PSHELL,2,1,.01
CQUAD4,101,2,11,22,33,44
$loads
ENDDATA
"""
    source=W.imported_source(Dict("name"=>"global_forces.bdf","text"=>text))
    cc,bulk=N.ReferenceParser.read_bulk_and_case(readlines(IOBuffer(source["flattened"])))
    cards=N.ReferenceParser.process_cards(bulk)
    model=N.build_model(cards,cc)
    N.resolve_nested_coords!(model);N.transform_geometry!(model)
    imported=W.imported_model(model,source,W.default_params();cards)
    @test N.needs_numerical_load_runtime(model)==numerical
    W.imported_prepare_loads!(numerical ? OpenJFEM : N,imported)
    payload=W.imported_mesh_payload(imported)
    full && return payload
    metadata && return payload["imported_deck"]["cases"]
    Dict(case["id"]=>case["loads"] for case in payload["load_cases"])
end

@testset "All source SIDs exclude combinations and repeated case references" begin
    control="SUBCASE 1\n LOAD=70\nSUBCASE 2\n LOAD=70\nSUBCASE 3"
    cards="""FORCE,10,22,0,4.,1.,0.,0.
PLOAD2,11,3.,101
MOMENT,12,33,0,5.,0.,1.,0.
LOAD,70,2.,1.,10,-1.,11"""
    payload=force_cases(control,cards;full=true)
    raw=payload["source_loads"]
    @test raw["pressure_unselected"]
    @test sort([r["sid"] for r in raw["external_loads"]])==[10,12]
    @test only(raw["pressure_faces"])["force"]≈[0.,0.,6.]
    @test only(filter(r->r["sid"]==10,raw["external_loads"]))["force"]==[4.,0.,0.]
    for c in payload["load_cases"][1:2]
        @test only(c["loads"]["pressure_faces"])["force"]≈[0.,0.,-12.]
        @test only(c["loads"]["external_loads"])["force"]==[8.,0.,0.]
    end
    @test isempty(last(payload["load_cases"])["loads"]["external_loads"])
    @test force_cases("",cards;full=true)["source_loads"]===nothing
end

@testset "Geometric card metadata and per-case exclusions" begin
    meta=only(force_cases("LOAD=10","""
FORCE1,10,33,7.,11,22
FORCE2,10,44,-6.,11,22,11,44
MOMENT1,10,11,4.,22,33
MOMENT2,10,22,5.,11,44,11,22""";metadata=true))
    @test sort([c["type"] for c in meta["load_cards"]])==["FORCE1","FORCE2","MOMENT1","MOMENT2"]
    @test !any(occursin("no recognized",w) for w in meta["warnings"])
    scalar=only(force_cases("LOAD=10","SLOAD,10,22,4.";metadata=true))
    @test only(scalar["load_cards"])["type"]=="SLOAD"
    cases=force_cases("""
SUBCASE 1
 LOAD=10
 DLOAD=800
 TEMP(LOAD)=900
SUBCASE 2
 LOAD=10
SUBCASE 3
 LOAD=40""","""
FORCE,10,22,0,1.,1.,0.,0.
PLOADB3,11,101,FY,1.,2.,3.
RFORCE1,11,11,0,1.,0.,0.,1.
PLOADX1,12,101,4.,4.,11,22
SPCD,13,22,1,.05
DEFORM,14,300,.01
LOAD,40,1.,1.,11,1.,12,1.,13
+,-1.,14,1.,14
TEMP,900,11,23.
DLOAD,800,1.,1.,801""";numerical=true)
    @test any(occursin("DLOAD=800",w) for w in cases[1]["external_warnings"])
    @test any(occursin("TEMP=900",w) for w in cases[1]["external_warnings"])
    @test isempty(cases[2]["external_warnings"])
    @test cases[1]["external_loads"]==cases[2]["external_loads"]
    warnings=cases[3]["external_warnings"]
    for kind in ("PLOADB3","RFORCE1","PLOADX1","SPCD")
        @test any(occursin(kind,w) for w in warnings)
    end
    @test !any(occursin("DEFORM",w) for w in warnings)
end

@testset "Point loads, geometric directions, LOAD combinations and body-free selection" begin
    cases=force_cases("""
SUBCASE 1
 LOAD=30
SUBCASE 2
 LABEL=Unloaded
SUBCASE 3
 LOAD=40""","""
FORCE,10,22,8,3.,2.,0.,0.
MOMENT,10,33,8,2.,0.,1.,0.
FORCE1,11,33,7.,11,22
FORCE2,11,44,-6.,11,22,11,44
MOMENT1,11,11,4.,22,33
MOMENT2,11,22,5.,11,44,11,22
FORCE1,11,11,4.,11,11
MOMENT2,11,22,5.,11,44,11,999
FORCE,11,99,0,3.,2.,0.,0.
LOAD,20,-2.,.5,10,1.,11
LOAD,30,1.,2.,20,1.,10
LOAD,40,1.,1.,10,-1.,10
GRAV,90,0,1.,0.,0.,1.""")
    case=cases[1]
    @test !case["available"] # The solver rejects geometric loads.
    @test length(case["external_loads"])==6
    rows=Dict(row["type"]=>row for row in case["external_loads"])
    @test rows["FORCE"]["force"]≈[0.,-6.,0.]
    @test rows["FORCE"]["position"]==[2.,0.,0.]
    @test rows["FORCE"]["gid"]==22 && rows["FORCE"]["node_index"]==1
    @test rows["MOMENT"]["moment"]≈[2.,0.,0.]
    @test rows["MOMENT"]["force"]==zeros(3)
    @test rows["FORCE1"]["force"]≈[-28.,0.,0.]
    @test rows["FORCE2"]["force"]≈[0.,0.,24.]
    @test rows["MOMENT1"]["moment"]≈[0.,-16.,0.]
    @test rows["MOMENT2"]["moment"]≈[0.,0.,20.]
    @test rows["FORCE1"]["sid"]==11
    @test any(occursin("999",w) for w in case["external_warnings"])
    @test any(occursin("coincident",w) for w in case["external_warnings"])
    @test isempty(cases[2]["external_loads"]) && !cases[2]["pressure_unselected"]
    @test isempty(cases[3]["external_loads"])
end

@testset "Raw SIDs, buckling preload and unresolved set diagnostics" begin
    cards="""
FORCE,10,11,0,3.,1.,0.,0.
MOMENT,12,22,0,-4.,0.,0.,1.
LOAD,13,1.,1.,10,2.,20
LOAD,15,1.,1.,15"""
    raw=force_cases("",cards)[1]
    @test raw["pressure_unselected"] && isempty(raw["pressure_faces"])
    @test sort([row["sid"] for row in raw["external_loads"]])==[10,12]
    cases=force_cases("""
SUBCASE 1
 LOAD=13
SUBCASE 2
 STATSUB=1
SUBCASE 3
 LOAD=15""",cards;sol=105)
    @test only(cases[1]["external_loads"])["force"]==[3.,0.,0.]
    @test cases[2]["external_loads"]==cases[1]["external_loads"]
    @test any(occursin("SID=20",w) for w in cases[2]["external_warnings"])
    @test any(occursin("Cyclic",w) for w in cases[3]["external_warnings"])
end

@testset "Point directions use position-dependent CID and preserve GRID moments" begin
    case=force_cases("LOAD=1","""
CORD2C,9,0,0.,0.,0.,0.,0.,1.
+,1.,0.,0.
FORCE,1,44,9,2.,1.,0.,0.
MOMENT,1,44,9,5.,0.,1.,0.""")[1]
    @test case["available"] && isempty(case["external_warnings"])
    force,moment=case["external_loads"]
    @test force["force"]≈[0.,2.,0.]
    @test moment["moment"]≈[-5.,0.,0.]
    @test only(case["force_stations"])["force"]==force["force"]
    @test only(case["moment_stations"])["moment"]==moment["moment"]
end

@testset "Surface contributions retain their type and geometry under cancellation" begin
    case=force_cases("LOAD=20","""
PLOAD,10,2.,11,22,33,44
PLOAD2,11,3.,101
PLOAD4,12,101,5.,,,,
+,0,0.,0.,1.
LOAD,20,1.,1.,10,1.,11,-1.,12""")[1]
    @test isempty(case["external_loads"])
    @test only(case["pressure_faces"])["force"]==zeros(3)
    rows=Dict(row["type"]=>row for row in case["pressure_by_type"])
    @test rows["PLOAD"]["force"]≈[0.,0.,4.]
    @test rows["PLOAD2"]["force"]≈[0.,0.,6.]
    @test rows["PLOAD4"]["force"]≈[0.,0.,-10.]
    @test rows["PLOAD4"]["prescribed"] && !rows["PLOAD2"]["prescribed"]
    @test rows["PLOAD"]["nodes"]==[0,1,2,3]
end

@testset "Solid PLOAD4 outward corner sequence, inward pressure" begin
    case=force_cases("LOAD=1","""
GRID,55,,0.,0.,1.
PSOLID,3,1
CTETRA,102,3,11,22,44,55
PLOAD4,1,102,1.,2.,3.,,11,55""")[1]
    row=only(case["pressure_faces"])
    @test row["nodes"]==[0,1,3]
    @test row["pressures"]==[1.,3.,2.]
    @test row["force"]≈[0.,0.,2.]
    @test row["moment"]≈[2/3,-3/2,0.]
end

@testset "PLOAD4 LINE selected edges, explicit zeros, tractions and free moments" begin
    case=force_cases("LOAD=50","""
PLOAD4,10,101,2.,4.,,,
+,0,,,,LINE,NORM
PLOAD4,11,101,,3.,,,
+,0,,,,LINE,TANG
PLOAD4,12,101,0.,6.,,,
+,8,1.,0.,0.,LINE
PLOAD4,13,101,-3.,3.,,,
+,0,,,,LINE,Z
LOAD,50,1.,2.,10,1.,11,-1.,12
+,1.,13""")[1]
    @test isempty(case["pressure_faces"])
    @test length(case["external_loads"])==4
    rows=Dict(row["sid"]=>row for row in case["external_loads"])
    @test rows[10]["type"]=="PLOAD4 LINE"
    @test rows[10]["position"]==[1.,0.,0.]
    @test rows[10]["nodes"]==[0,1] && rows[10]["weights"]==[.5,.5]
    @test rows[10]["line"]["fa"]≈[0.,-4.,0.]
    @test rows[10]["line"]["fb"]≈[0.,-8.,0.]
    @test rows[10]["force"]≈[0.,-12.,0.]
    @test rows[10]["moment"]≈[0.,0.,-4/3]
    @test rows[11]["position"]==[2.,.5,0.]
    @test rows[11]["force"]≈[0.,3.,0.]
    @test rows[12]["force"]≈[0.,-6.,0.]
    @test rows[12]["moment"]≈[0.,0.,-2.]
    @test rows[13]["force"]==zeros(3)
    @test rows[13]["moment"]≈[0.,-2.,0.]
end

@testset "Native GRAV, ACCEL1 and RFORCE retain isolated mechanical load effects" begin
    bodycards="""
CONM2,71,22,0,3.
GRAV,20,8,2.,1.,0.,0.
ACCEL1,21,0,3.,0.,0.,1.
+,22
RFORCE,22,11,0,1.,0.,0.,1.,1
FORCE,23,11,0,5.,1.,0.,0.
FORCE1,23,11,4.,11,22
PLOAD2,23,4.,101
LOAD,30,1.,-2.,20,3.,21,.5,22
+,1.,23"""
    case=force_cases("LOAD=30",bodycards;numerical=true)[1]
    rows=Dict(row["type"]=>row for row in case["external_loads"])
    @test !case["available"] && length(rows)==5
    @test rows["GRAV"]["force"]≈[0.,-12.,0.]
    @test rows["ACCEL1"]["force"]≈[0.,0.,27.]
    @test rows["RFORCE"]["force"]≈[12pi^2,0.,0.]
    @test rows["FORCE"]["force"]≈[5.,0.,0.]
    @test only(case["pressure_faces"])["force"]≈[0.,0.,8.]
    raw=force_cases("",bodycards;numerical=true)[1]
    @test raw["pressure_unselected"]
    @test only(filter(row->row["type"]=="GRAV",raw["external_loads"]))["force"]≈[0.,6.,0.]
    offset=force_cases("LOAD=1","""
CONM2,71,22,0,3.,0.,1.,0.
GRAV,1,0,2.,0.,0.,1.
GRAV,1,999,1.,0.,0.,1.""";numerical=true)[1]
    @test only(offset["external_loads"])["moment"]≈[6.,0.,0.]
    @test any(occursin("CID=999",w) for w in offset["external_warnings"])
end

# Run from the repository root with julia --project=. APPS/JFEM-Boxer/test/imported_beam_accel_test.jl
using Test, LinearAlgebra
import OpenJFEM
const IMPORT_REPO=normpath(joinpath(@__DIR__,"..","..",".."))
include(joinpath(@__DIR__,"..","src","reference_import_native_runtime.jl"))
include(joinpath(@__DIR__,"..","src","reference_import_runtime.jl"))
const N=ImportNative
const W=WingFEGen

function linear_case(loads;selection="",member="CBAR,100,1,1,2,0.,0.,1.",numerical=true)
    text="""
SOL 101
CEND
$selection
BEGIN BULK
GRID,1,,0.,0.,0.
GRID,2,,0.,4.,0.
GRID,3,,3.,4.,0.
GRID,4,,0.,2.,0.
MAT1,1,7.0E10,,.3,0.
PBAR,1,1,1.,1.,1.,1.
$member
$loads
ENDDATA
"""
    source=W.imported_source(Dict("name"=>"beam.bdf","text"=>text))
    cc,bulk=N.ReferenceParser.read_bulk_and_case(readlines(IOBuffer(source["flattened"])))
    cards=N.ReferenceParser.process_cards(bulk)
    model=N.build_model(cards,cc)
    N.resolve_nested_coords!(model)
    N.transform_geometry!(model)
    imported=W.imported_model(model,source,W.default_params();cards)
    @test N.needs_numerical_load_runtime(model)==numerical
    W.imported_prepare_loads!(numerical ? OpenJFEM : N,imported)
    one=only(W.imported_mesh_payload(imported)["load_cases"])["loads"]
    one["external_loads"],one["external_warnings"]
end

@testset "SLOAD in the GRID displacement basis and scalar points" begin
    loads="""
CORD2R,8,0,0.,0.,0.,0.,0.,1.
+,0.,1.,0.
GRID,5,,1.,4.,0.,8
SPOINT,200
SLOAD,51,5,2.,4,-4.,200,8.
SLOAD,52,1,5.
LOAD,50,1.,-2.,51"""
    rows,warnings=linear_case(loads;selection="LOAD=50",numerical=false)
    @test length(rows)==2
    @test all(r["type"]=="SLOAD" for r in rows)
    @test sum(r["force"] for r in rows)≈[8.,-4.,0.]
    @test sum(cross(r["position"],r["force"]) for r in rows)≈[0.,0.,-20.]
    @test any(occursin("point 200",w) for w in warnings)
end

@testset "PLOAD1 point, trapezoid, pure couple and projected length" begin
    loads="""
PLOAD1,10,100,FZ,FR,0.,0.,1.,6.
PLOAD1,11,100,FYE,FR,.25,5.
PLOAD1,12,100,MX,LE,1.,2.,3.,4.
PLOAD1,13,100,FZ,FR,0.,-3.,1.,3.
PLOAD1,14,101,FX,FRPR,0.,5.,1.,5.
PLOAD1,15,100,MYE,LE,2.,4.,2.,4.
LOAD,20,-2.,1.,10,-1.,11"""
    member="CBAR,100,1,1,2,0.,0.,1.\nCBAR,101,1,1,3,0.,0.,1."
    rows,warnings=linear_case(loads;member)
    @test isempty(warnings)
    each=Dict(r["sid"]=>r for r in rows)
    @test length(each)==6
    @test each[10]["force"]≈[0,0,12]
    @test each[10]["moment"]≈[8,0,0]
    @test each[10]["line"]["fb"]≈[0,0,6]
    @test each[10]["moment"]+cross(each[10]["position"],each[10]["force"])≈[32,0,0]
    @test each[11]["position"]≈[0,1,0]
    @test each[11]["force"]≈[0,0,5]
    @test !haskey(each[11],"line")
    @test each[12]["force"]==zeros(3)
    @test each[12]["moment"]≈[6,0,0]
    @test each[12]["line"]["ma"]≈[2,0,0]
    @test each[13]["force"]==zeros(3)
    @test each[13]["moment"]≈[8,0,0]
    @test each[14]["force"]≈[20,0,0]
    @test each[15]["moment"]≈[0,0,4]
    rows,warnings=linear_case(loads;member,selection="LOAD=20")
    @test isempty(warnings)
    @test length(rows)==2
    @test sum(r["force"] for r in rows)≈[0,0,-14]
    @test sum(r["moment"]+cross(r["position"],r["force"]) for r in rows)≈[-54,0,0]
end

@testset "ACCEL spatial interpolation and offset mass" begin
    loads="""
CONM2,71,1,0,2.
CONM2,72,2,0,3.
CONM2,73,4,0,4.,1.,0.,0.
ACCEL,3,,0.,0.,1.,Y
+,1.,2.,3.,4.
LOAD,30,-1.,2.,3"""
    rows,warnings=linear_case(loads;selection="LOAD=30")
    @test isempty(warnings)
    each=Dict(r["gid"]=>r for r in rows)
    @test length(each)==3
    @test each[1]["force"]≈[0,0,-8]
    @test each[2]["force"]≈[0,0,-24]
    @test each[4]["force"]≈[0,0,-24]
    @test each[4]["moment"]≈[0,24,0]
    invalid=replace(loads,"1.,2.,3.,4."=>"1.,2.,1.,4.")
    rows,warnings=linear_case(invalid;selection="LOAD=30")
    @test isempty(rows)
    @test any(occursin("LOC/VAL",w) for w in warnings)
end

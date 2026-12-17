# Run in the shared Julia project, using the same read-only import path as Boxer.
using Test, LinearAlgebra
const IMPORT_REPO=normpath(joinpath(@__DIR__,"..","..",".."))
include(joinpath(@__DIR__,"..","src","reference_import_native_runtime.jl"))
include(joinpath(@__DIR__,"..","src","reference_import_runtime.jl"))
const N=ImportNative
const W=WingFEGen

function pressure_cases(control,loads;sol=101)
    pressure_cases("""
SOL $sol
CEND
$control
BEGIN BULK
GRID,11,,0.,0.,0.
GRID,22,,1.,0.,0.
GRID,33,,1.,1.,0.
GRID,44,,0.,1.,0.
GRID,55,,0.,0.,1.
GRID,66,,1.,0.,1.
GRID,77,,1.,1.,1.
GRID,88,,0.,1.,1.
CORD2R,8,0,0.,0.,0.,0.,0.,1.
+,0.,1.,0.
MAT1,1,7.0E10,,.3,2700.
PSHELL,2,1,.01
PSOLID,3,1
CQUAD4,101,2,11,22,33,44
CTRIA3,102,2,55,66,77
CTETRA,103,3,11,22,44,55
CHEXA,104,3,11,22,33,44,55,66
+,77,88
CPENTA,105,3,11,22,33,55,66,77
$loads
ENDDATA
""")
end

function pressure_cases(text)
    source=W.imported_source(Dict("name"=>"pressures.bdf","text"=>text))
    lines=N.ReferenceParser.convert_mystran_to_reference(readlines(IOBuffer(source["flattened"])))
    cc,bulk=N.ReferenceParser.read_bulk_and_case(lines)
    cards=N.ReferenceParser.process_cards(bulk)
    model=N.build_model(cards,cc)
    N.resolve_nested_coords!(model); N.transform_geometry!(model)
    imported=W.imported_model(model,source,W.default_params();cards)
    W.imported_prepare_loads!(N,imported)
    payload=W.imported_mesh_payload(imported)
    Dict(case["id"]=>case["loads"] for case in payload["load_cases"])
end

@testset "Mixed free- and fixed-field public BDF" begin
    path=joinpath(IMPORT_REPO,"validation","cases","MYSTRAN_sol101_simple","model.bdf")
    cases=pressure_cases(read(path,String))
    @test isempty(cases[1]["pressure_faces"])
    for (id,kind) in [(2,"PLOAD2"),(3,"PLOAD4")]
        face=only(cases[id]["pressure_faces"])
        @test face["type"]==kind && face["eid"]==11
        @test face["pressures"]==fill(1.1,4)
        @test face["direction"]≈[0.,0.,1.]
        @test face["area"]≈2500.
        @test face["center"]≈[25.,25.,0.]
        @test face["force"]≈[0.,0.,2750.]
        @test face["moment"]≈[68750.,-68750.,0.]
    end
end

@testset "Pressure cards, combinations and case selection" begin
    cases=pressure_cases("""
SUBCASE 1
 LOAD=30
SUBCASE 2
 LOAD=40
SUBCASE 3
 LABEL=Unloaded
SUBCASE 4
 LOAD=41
SUBCASE 5
 LOAD=42""","""
PLOAD2,10,3.,101,THRU,102
PLOAD4,11,101,-4.
LOAD,20,-2.,.5,10
LOAD,30,1.,2.,20,.25,11
PLOAD4,40,101,2.,,,,
+,8,1.,0.,0.
PLOAD4,41,101,1.,2.,-4.,-7.
LOAD,42,1.,1.,10,-1.,10""")
    first=cases[1]
    @test first["available"] && !first["pressure_unselected"]
    @test isempty(first["pressure_warnings"])
    @test length(first["pressure_faces"])==2
    quad,tri=first["pressure_faces"]
    @test quad["nodes"]==[0,1,2,3]
    @test quad["eid"]==101 && quad["sid"]===nothing
    @test quad["pressures"]==fill(-7.,4)
    @test quad["force"]≈[0.,0.,-7.]
    @test quad["moment"]≈[-3.5,3.5,0.]
    @test tri["nodes"]==[4,5,6]
    @test tri["pressures"]==fill(-6.,3)
    @test tri["direction"]≈[0.,0.,1.]
    @test sum(row["force"] for row in first["force_stations"])≈[0.,0.,-10.]
    @test only(cases[2]["pressure_faces"])["direction"]≈[0.,1.,0.] atol=1e-14
    @test only(cases[2]["pressure_faces"])["force"]≈[0.,2.,0.]
    @test only(cases[2]["pressure_faces"])["moment"]≈[0.,0.,1.]
    @test isempty(cases[3]["pressure_faces"]) && !cases[3]["pressure_unselected"]
    # Preserve the authored P1–P4 even if the native solver cannot integrate
    # nonuniform pressure on this element. Do not mask its diagnostic.
    @test !cases[4]["available"] && !isempty(cases[4]["pressure_warnings"])
    @test only(cases[4]["pressure_faces"])["pressures"]==[1.,2.,-4.,-7.]
    @test isempty(cases[5]["pressure_faces"])
end

@testset "Raw source SIDs, malformed faces, and SOL105 preload" begin
    raw=pressure_cases("","""
PLOAD,5,2.,11,22,33
PLOAD,5,1.,22,33,11
PLOAD,6,-3.,11,22,33
PLOAD,6,9.,11,22,999
PLOAD2,6,4.,909
PLOAD4,6,101,7.,,,,
+,0,0.,0.,0.,LINE""")[1]
    @test raw["pressure_unselected"] && isempty(raw["force_stations"])
    @test length(raw["pressure_warnings"])==3
    @test length(raw["pressure_faces"])==2
    a,b=raw["pressure_faces"]
    @test (a["sid"],b["sid"])==(5,6)
    @test a["eid"]==105 && a["pressures"]==fill(3.,3)
    # GRID PLOAD retains the authored +Z even though it happens to match a
    # CPENTA face. Cyclically permuted copies still integrate to the same load.
    @test a["force"]≈[0.,0.,1.5]
    @test a["moment"]≈[.5,-1.,0.]
    @test b["pressures"]==fill(-3.,3)
    cases=pressure_cases("SUBCASE 7\n LOAD=8\nSUBCASE 9\n STATSUB=7","PLOAD2,8,4.,101";sol=105)
    @test only(cases[7]["pressure_faces"])["pressures"]==fill(4.,4)
    @test cases[9]["pressure_faces"]===cases[7]["pressure_faces"]
end

@testset "PLOAD4 THRU and cancellation across interleaved directions" begin
    loads=pressure_cases("LOAD=22","""
PLOAD4,22,101,5.,,,,THRU,102
PLOAD4,22,101,8.,,,,
+,0,0.,1.,0.
PLOAD4,22,101,-5.""")[1]
    @test loads["available"] && isempty(loads["pressure_warnings"])
    @test length(loads["pressure_faces"])==2
    quad=only(filter(f->f["eid"]==101,loads["pressure_faces"]))
    @test quad["direction"]≈[0.,1.,0.]
    @test quad["pressures"]==fill(8.,4)
    @test quad["force"]≈[0.,8.,0.]
    @test quad["moment"]≈[0.,0.,4.]
end

@testset "Solid positive pressure points into the volume" begin
    cases=pressure_cases("SUBCASE 1\n LOAD=1\nSUBCASE 2\n LOAD=2\nSUBCASE 3\n LOAD=3\nSUBCASE 4\n LOAD=4","""
PLOAD4,1,103,2.,,,,11,55
PLOAD4,2,104,3.,,,,77,55
PLOAD4,3,105,5.,,,,55
PLOAD4,4,105,-4.,,,,11,66""")
    for (i,nodes,direction) in ((1,[0,1,3],[0.,0.,1.]), (2,[4,5,6,7],[0.,0.,-1.]),
                                (3,[4,5,6],[0.,0.,-1.]), (4,[0,1,4,5],[0.,1.,0.]))
        @test cases[i]["available"]
        row=only(cases[i]["pressure_faces"])
        @test sort(row["nodes"])==nodes
        @test row["direction"]≈direction
        f=sum(r["force"] for r in cases[i]["force_stations"])
        @test normalize(f)≈direction*sign(row["pressures"][1])
        @test row["force"]≈f
        @test row["moment"]≈cross(row["center"],f)
    end
    @test only(cases[2]["pressure_faces"])["moment"]≈[-1.5,1.5,0.]
    @test only(cases[4]["pressure_faces"])["moment"]≈[2.,0.,-2.]
end

@testset "GRID winding, ambiguous ownership, and pressure couples" begin
    cases=pressure_cases("SUBCASE 1\n LOAD=1\nSUBCASE 2\n LOAD=2\nSUBCASE 3\n LOAD=3","""
PLOAD,1,3.,11,44,33,22
PLOAD,2,4.,11,44,88,55
PLOAD4,3,101,-1.,1.,1.,-1.""")
    ambiguous=only(cases[1]["pressure_faces"])
    @test ambiguous["eid"]===nothing # Shell and hexahedron have the same corners.
    @test ambiguous["force"]≈[0.,0.,-3.]
    solid=only(cases[2]["pressure_faces"])
    @test solid["eid"]==104
    @test solid["force"]≈[4.,0.,0.]
    couple=only(cases[3]["pressure_faces"])
    @test iszero(couple["force"])
    @test couple["moment"]≈[0.,-1/6,0.]
    @test couple["moment_center"]≈couple["moment"]
end

function patch_cases(elements,loads;z=0.,origin=0.)
    pressure_cases("""
SOL 101
CEND
LOAD=1
BEGIN BULK
GRID,11,,$origin,0.,0.
GRID,22,,$(origin+1),0.,0.
GRID,33,,$(origin+1),1.,$z
GRID,44,,$origin,1.,0.
MAT1,1,7.0E10,,.3,2700.
PSHELL,2,1,.01
$elements
$loads
ENDDATA
""")[1]["pressure_faces"]
end

@testset "Bilinear pressure on a warped quadrilateral" begin
    # x=(r,s,rs), dA=(-s,-r,1) dr ds, p=1+2r+3s+4rs for r,s in [0,1].
    # Integrate the polynomials exactly for normal pressure. The independent
    # fixed-direction reference uses high-order integration of sqrt(1+r²+s²).
    element="CQUAD4,101,2,11,22,33,44"
    card="PLOAD4,1,101,1.,3.,10.,4.,,"
    face=only(patch_cases(element,card;z=1.))
    @test face["force"]≈[-8/3,-31/12,9/2]
    @test face["moment"]≈[15/4,-265/72,1/12]
    @test face["area"]≈1.2807892752734047 atol=1e-11
    @test face["center"]≈[.5251560400538704,.5251560400538704,.2745572005724967] atol=1e-11
    @test face["moment_center"]≈face["moment"]-cross(face["center"],face["force"])
    @test face["unit_force"]≈[-.5,-.5,1.]
    @test face["unit_moment_center"]≈[2/3,-2/3,0.]-cross(face["center"],face["unit_force"])
    shifted=only(patch_cases(element,"PLOAD4,1,101,-1.,1.,8.,2.,,";z=1.))
    @test face["force"]-2*face["unit_force"]≈shifted["force"]
    @test face["moment_center"]-2*face["unit_moment_center"]≈shifted["moment_center"]
    fixed=only(patch_cases(element,card*"\n+,0,0.,0.,2.";z=1.))
    @test !haskey(fixed,"unit_force") && !haskey(fixed,"unit_moment_center")
    fixed_shifted=only(patch_cases(element,"PLOAD4,1,101,-1.,1.,8.,2.,,\n+,0,0.,0.,2.";z=1.))
    @test fixed["force"]-2*fixed["area"]*fixed["direction"]≈fixed_shifted["force"]
    @test fixed["moment_center"]≈fixed_shifted["moment_center"]
    @test fixed["force"]≈[0.,0.,6.050460066773014] atol=1e-10
    @test fixed["moment"]≈[3.720687433482066,-3.611336279669703,0.] atol=1e-10
    # Equal pressures along opposite centre directions do not cancel on a
    # warped patch if one direction is fixed while the other follows dA.
    mixed=patch_cases(element,"PLOAD2,1,1.,101\nPLOAD4,1,101,1.,,,,,\n+,0,1.,1.,-2.";z=1.)
    @test length(mixed)==2
    @test sum(row["force"] for row in mixed)≈[-.5,-.5,1.]+face["area"]*normalize([1.,1.,-2.])
    # Translation by 10^11 must not destroy the small local pressure couple.
    translated=only(patch_cases(element,card;z=1.,origin=1.e11))
    @test translated["moment_center"]≈face["moment_center"] atol=1e-12
    @test translated["unit_moment_center"]≈face["unit_moment_center"] atol=1e-12
    @test translated["moment"]≈face["moment"]+cross([1.e11,0.,0.],face["force"])
end

@testset "Triangle area, first moment and GRID-only ownership" begin
    el="CTRIA3,101,2,11,22,44"
    triangle=only(patch_cases(el,"PLOAD4,1,101,1.,2.,3."))
    @test triangle["area"]≈.5
    @test triangle["center"]≈[1/3,1/3,0.]
    @test triangle["force"]≈[0.,0.,1.]
    @test triangle["moment"]≈[3/8,-1/3,0.]
    reversed=only(patch_cases(el,"PLOAD,1,2.,11,44,22"))
    @test reversed["eid"]==101
    @test reversed["force"]≈[0.,0.,-1.]
    @test only(patch_cases(el,"PLOAD,1,2.,11,22,33"))["eid"]===nothing
    balanced=only(patch_cases(el,"PLOAD2,1,2.,101\nPLOAD,1,2.,11,44,22"))
    @test balanced["eid"]==101
    @test all(iszero(balanced[k]) for k in ("pressures","force","moment","moment_center"))
    # Do not silently attribute a PLOAD to one of two coincident elements.
    overlap=patch_cases(el*"\nCTRIA3,102,2,11,22,44",
                        "PLOAD2,1,2.,101\nPLOAD,1,2.,11,44,22")
    @test map(f->f["eid"],overlap)==[101,nothing]
    @test sum(f["force"] for f in overlap)≈zeros(3) atol=1e-14
end

@testset "Midside geometry on quadratic shells" begin
    # z = r (1-r) at all nodes. The curvature affects physical area and
    # creates an in-plane resultant missed by a corner-only calculation.
    tri=only(patch_cases("""
GRID,55,,.5,0.,.25
GRID,66,,.5,.5,.25
GRID,77,,0.,.5,0.
CTRIA6,101,2,11,22,44,55,66,77""","PLOAD2,1,1.,101"))
    @test tri["force"]≈[-1/6,0.,.5]
    @test tri["unit_force"]≈tri["force"]
    @test tri["unit_moment_center"]≈tri["moment_center"]
    @test tri["moment"]≈[1/6,-11/60,1/12]
    @test tri["area"]≈(sqrt(2)+asinh(1))/4 atol=1e-7
    quad=only(patch_cases("""
GRID,55,,.5,0.,.25
GRID,66,,1.,.5,0.
GRID,77,,.5,1.,.25
GRID,88,,0.,.5,0.
CQUAD8,101,2,11,22,33,44,55,66
+,77,88""","PLOAD4,1,101,1.,3.,3.,1."))
    @test quad["force"]≈[1/3,0.,2.]
    @test quad["moment"]≈[1.,-17/15,-1/6]
    @test quad["area"]≈(sqrt(2)+asinh(1))/2 atol=1e-7
end

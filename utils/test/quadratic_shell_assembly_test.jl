module QuadraticShellAssemblyFixture
using Test, LinearAlgebra, OpenJFEM
const F = OpenJFEM.FEM
const S = OpenJFEM.Solver
const P = OpenJFEM.ReferenceParser

@testset "Quadratic shell orientation fields" begin
    # The four thicknesses in a CQUAD8 precede the material axis.
    card = Any["SMALL", "CQUAD8", 1, 1, 1,2,3,4,5,6,7,8, 2,2,2,2, "50"]
    el = P.extract_shells([card])["1"]
    @test el["MCID_SPECIFIED"] && el["MCID"] == 50
    @test el["NODES"] == collect(1:8)
    card[end] = "+30."
    angle = P.extract_shells([card])["1"]
    @test !angle["MCID_SPECIFIED"] && angle["THETA"] == 30
    card[end] = ""
    @test !P.extract_shells([card])["1"]["MCID_SPECIFIED"]
    xy = [0. 0.; 1. 0.; 1. 1.; 0. 1.; .5 0.; 1. .5; .5 1.; 0. .5]
    xyz = hcat(xy,zeros(8))
    R,_ = F.quad8_shell_axes(xyz)
    cords = Dict("50"=>Dict("U"=>[0.,1.,0.],"V"=>[-1.,0.,0.]))
    @test S._quadratic_material_angle(el,xyz,R,cords) ≈ pi/2
    @test S._quadratic_material_angle(angle,xyz,R,cords) ≈ pi/6
    @test S._quadratic_rotate([7. 1. 0.; 1. 2. 0.; 0. 0. 3.],pi/2) ≈
        [2. 1. 0.; 1. 7. 0.; 0. 0. 3.]
end

@testset "Initial stress on the full quadratic interpolation" begin
    for (name,xy,area) in (
            ("CQUAD8", [0. 0.;2. 0.;2. 1.;0. 1.;1. 0.;2. .5;1. 1.;0. .5],2.),
            ("CTRIA6", [0. 0.;2. 0.;0. 1.;1. 0.;1. .5;0. .5],1.))
        mktempdir() do dir
            file = joinpath(dir,"plate.bdf")
            open(file,"w") do io
                println(io,"SOL 105\nCEND\nBEGIN BULK\nPARAM,COUPMASS,1")
                println(io,"MAT1,1,7.E10,,.3,2700.\nPSHELL,1,1,.005,1,,1")
                # Rotate one GRID's displacement system by 90 degrees.
                println(io,"CORD2R,20,0,0.,0.,0.,0.,0.,1.\n+,0.,1.,0.")
                for (i,p) in enumerate(eachrow(xy))
                    println(io,"GRID,$i,,",join(p,','),",0.,",i==2 ? 20 : 0)
                end
                println(io, name, ",1,1,1,2,3,4,5,6", name=="CQUAD8" ? "\n+,7,8" : "")
                println(io,"ENDDATA")
            end
            model = OpenJFEM.bdf_to_model(file)
            captured = Int[]
            K,ids,coords,nd,R,_,rbe,normals = S.assemble_stiffness(model;
                element_capture=(eid,pid,dofs,Ke)->push!(captured,length(dofs)))
            @test captured == [6size(xy,1)]
            @test abs(R[ids[2]][1,2]) ≈ 1
            u=zeros(nd); slope=zeros(nd); constant=zeros(nd)
            for (nid,i) in ids
                x,y = xy[nid,:]
                d = 6(i-1) .+ (1:3)
                u[d] .= R[i]' * [x,-.3y,0.]
                slope[d] .= R[i]' * [0.,0.,x]
                constant[d] .= R[i]' * [1.,2.,3.]
            end
            kg(v) = S.assemble_geometric_stiffness(model,ids,coords,R,nd,v,normals,rbe)
            strain=1e-4
            Kg=kg(strain*u)
            @test dot(u,K*u) ≈ 7e10*.005*area rtol=2e-10
            @test dot(slope,Kg*slope) ≈ 7e10*.005*strain*area rtol=2e-10
            @test norm(Kg*constant) < 1e-10*norm(Kg)
            @test kg(-strain*u) ≈ -Kg rtol=1e-11
            @test norm(kg(zeros(nd))) == 0
            @test Kg ≈ Kg' rtol=1e-12
            M=S.assemble_modal_mass(model,ids,coords,R,nd)
            @test dot(constant,M*constant) ≈ 14*2700*.005*area rtol=1e-10
            if name=="CTRIA6"
                # Three surface samples per translation. The physical inertia
                # operator used for body loads still integrates all six modes.
                @test rank(Matrix(M); rtol=1e-10) == 9
                physical=F.consistent_mass_shell_higher_order(hcat(xy,zeros(6)),(1.,0.,0.))
                @test rank(physical; rtol=1e-10) == 18
            end
        end
    end
end

@testset "Bilinear shell initial stress on skew and tapered surfaces" begin
    # In-plane rotation of the entire panel must preserve initial stress work.
    xy = [0. 0.;2. 0.;2.5 1.;0.5 1.;1. 0.;2.25 .5;1.5 1.;.25 .5]
    xyz = hcat(xy,.1 .* xy[:,2])
    A = [20. 3. 0.;3. 8. 0.;0. 0. 5.]
    Q = [0. 0. 1.;1. 0. 0.;0. 1. 0.]
    W = kron(Matrix{Float64}(I,16,16),Q)
    u = zeros(48)
    u[1:6:end] .= xyz[:,1] .* (1 .+ xyz[:,2])
    u[2:6:end] .= xyz[:,1].^2
    kg(x,v) = S._quadratic_shell_geometric((xyz=x,membrane=A,coupling=nothing),v)
    @test kg(xyz*Q',W*u) ≈ W*kg(xyz,u)*W' rtol=2e-12
    rigid = zeros(48)
    for i in 1:8
        omega = [.3,-.25,.1]
        rigid[6i-5:6i-3] .= cross(omega,xyz[i,:])
        rigid[6i-2:6i] .= omega
    end
    @test norm(kg(xyz,rigid)) < 1e-12*norm(kg(xyz,u))

    # ux=x*y produces a linear variation of Nx across a rectangle.
    panel = [0. 0.;2. 0.;2. 1.;0. 1.]
    u4 = zeros(24)
    u4[1:6:end] .= panel[:,1].*panel[:,2]
    N = S._cquadr_prestress(panel,u4,[10.,1.5,5.],A)
    @test N[:,1] ≈ 10 .* (1 .+ [-1.,-1.,1.,1.] ./ sqrt(3))
    @test N[:,2:3] == repeat([1.5 5.],4,1)
    panel[3,1] = 1.75
    u4[1:6:end] .= panel[:,1]
    u4[2:6:end] .= panel[:,2]
    N = S._cquadr_prestress(panel,u4,[23.,11.,0.],A)
    @test N ≈ repeat([23. 11. 0.],4,1)
end
end

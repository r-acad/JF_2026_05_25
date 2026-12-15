module CQUADRKinematicsFixture
using OpenJFEM, LinearAlgebra, Test
const J = OpenJFEM
const S = J.Solver

@testset "CQUADR projected membrane work and rigid rotations" begin
    E, nu, t = 70e9, .3, .005
    G = E/(2*(1+nu))
    prop = Dict{String,Any}("TYPE"=>"PSHELL","MID"=>1,"MID2"=>1,"MID3"=>1,"T"=>t)
    mat = Dict{String,Any}("TYPE"=>"MAT1","E"=>E,"NU"=>nu,"G"=>G)
    model = Dict{String,Any}("PSHELLs"=>Dict("1"=>prop),"MATs"=>Dict("1"=>mat))
    el = Dict{String,Any}("TYPE"=>"CQUADR","PID"=>1,"NODES"=>collect(1:4),"ID"=>1)
    ids = Dict(i=>i for i in 1:4)
    R = [Matrix{Float64}(I,3,3) for _ in 1:4]
    for h in (0., .08)
        X = [0. 0. h; .7 0. -h; .85 .5 h; .15 .5 -h]
        K, dofs = S._cquadr_operator(model,el,ids,X,R)
        @test dofs == collect(1:24)
        @test K ≈ K' rtol=2e-13
        @test count(>(2e-12opnorm(K)),eigvals(Symmetric(K))) == 18
        omega = [.3,-.6,.21]
        u = vcat([vcat(cross(omega,p)+[.1,.2,-.4],omega) for p in eachrow(X)]...)
        @test norm(K*u) < 1e-12opnorm(K)*norm(u)
        _, _, N = S._cquadr_geometric_operator(model,el,ids,X,R,u)
        @test norm(N) < 1e-12E*t
        # A skew panel's first edge and bisector generally differ. A
        # laminate angle without MCID uses the first edge as its datum.
        ctx = S._cquadr_context(model,el,ids,X,R)
        edge = ctx.local_coords[2,:] - ctx.local_coords[1,:]
        prop["TYPE"] = "PCOMP_CLT"
        @test S._shell_section_angle(model,el,ctx,X; edge_reference=true) ≈ atan(edge[2],edge[1])
        prop["TYPE"] = "PSHELL"
    end
    # A uniform drill relative to a stationary membrane has no Allman
    # edge displacement. Its spin energy integrates over the whole face.
    X = [0. 0. 0.; .7 0. 0.; .7 .5 0.; 0. .5 0.]
    ctx = S._cquadr_context(model,el,ids,X,R)
    P,W = S._cquadr_projection(ctx.local_coords)
    z = zeros(24)
    z[6:6:end] .= 1
    @test P*z ≈ z atol=1e-14
    @test dot(z,W*z) ≈ .7*.5 rtol=1e-13
    # Alternating rotations stretch one pair of edges and shorten the other.
    z[6:6:end] .= (1.,-1.,1.,-1.)
    B, _ = S._shell_quad_B_center(ctx.local_coords)
    @test B*(P*z) ≈ [.5/(3*.7),-.7/(3*.5),0.] atol=1e-13
    # On a tapered face the five assumed stresses must be independent.
    # The four relative-spin modes restore the remaining membrane rank,
    # without changing the exact work of an affine extension.
    lc = [0. 0.; .7 0.; .73 .5; .08 .5]
    lc .-= sum(lc,dims=1)/4
    Cm = (E*t/(1-nu^2)) .* [1. nu 0.; nu 1. 0.; 0. 0. (1-nu)/2]
    Kmem = S._cquadr_membrane(lc,Cm)
    _, spin = S._cquadr_projection(lc)
    @test rank(Kmem) == 5
    @test rank(Kmem + G*t*spin) == 9
    affine = zeros(24)
    affine[1:6:end] .= lc[:,1]
    @test dot(affine,(Kmem + G*t*spin)*affine) ≈ .5*(.7+.65)/2*Cm[1,1]
    # The TACS four-node residual uses a common interpolation for
    # CQUAD4 and CQUADR, independent of the reference element.
    Kt, _ = J._tacs_quad4_shell_operator(model,el,ids,X,R)
    K4, _ = J._tacs_quad4_shell_operator(model,merge(el,Dict("TYPE"=>"CQUAD4")),ids,X,R)
    @test K4 == Kt
    @test !isapprox(Kt,S._cquadr_operator(model,el,ids,X,R)[1])
    # A uniform rotation excites only the mean strip shear.
    K, _ = S._cquadr_operator(model,el,ids,X,R)
    ry = zeros(24)
    ry[5:6:end] .= 1
    D = E*t^3/(12*(1-nu^2))
    @test dot(ry,K*ry) ≈ .7*.5/(1/(5G*t/6)+.7^2/(16D)) rtol=2e-10
    # Exchange the two strip directions by cyclically renumbering a
    # nonsquare face. Both directions see the same mixed displacement.
    el["NODES"] = [2,3,4,1]
    Ky, map_y = S._cquadr_operator(model,el,ids,X,R)
    @test Ky ≈ K[map_y,map_y] rtol=5e-12
    mixed = zeros(24)
    mixed[3:6:end] .= (1.,-1.,1.,-1.)
    @test dot(mixed[map_y],Ky*mixed[map_y]) ≈ dot(mixed,K*mixed) rtol=5e-12
    # The alternating nodal deflections give shear amplitudes 2/L and
    # 2/W. Integrate the clamped shape curvature with three-point Gauss.
    L, W = .7, .5
    curvature(t) = 60*(1-6t+6t^2)
    integral = sum(w*curvature((1+x)/2)^2 for (x,w) in
        ((-sqrt(3/5),5/18),(0.,4/9),(sqrt(3/5),5/18)))
    flex(b) = 3/(L*W*(5G*t/6)) + 3b^2/(integral*W^2*D)
    @test dot(mixed,K*mixed) ≈ (2/L)^2/flex(W) + (2/W)^2/flex(L) rtol=2e-10
    el["NODES"] = collect(1:4)
    prop["MID"] = 0
    Kb, _ = S._cquadr_operator(model,el,ids,X,R)
    m = [6(i-1)+j for i in 1:4 for j in (1,2,6)]
    extension = zeros(24)
    extension[1:6:end] .= X[:,1]
    @test norm(Kb*extension) < 1e-12opnorm(Kb)
    @test Kb[6,6] ≈ 1e-6*G*t*.7*.5
    model["PARAM_K6ROT"] = 0.
    Kb, _ = S._cquadr_operator(model,el,ids,X,R)
    @test iszero(Kb[m,m]) && norm(Kb) > 0
end

@testset "CQUADR varying membrane resultants" begin
    prestress = S._cquadr_prestress
    C = [12. 3. 1.; 3. 10. -2.; 1. -2. 4.]
    mean = [5.,3.,1.]
    r = [-1.,1.,1.,-1.]
    s = [-1.,-1.,1.,1.]
    X = [r s/2]
    u = zeros(24)
    # u = r*s gives epsilon_x = s and gamma_xy = 2r. The latter
    # contributes to Nyy even though the direct y strain vanishes.
    u[1:6:end] .= r .* s
    N = prestress(X,u,mean,C)
    @test N[:,1] ≈ mean[1] .+ 12s/sqrt(3)
    @test N[:,2] ≈ mean[2] .- 4r/sqrt(3)
    @test N[:,3] == fill(mean[3],4)
    # In a skew basis, y = s/2 + r/4. The same displacement has
    # epsilon_x = s - r/2 and changes the Poisson contribution.
    X[:,2] .+= r/4
    N = prestress(X,u,mean,C)
    @test N[:,2] ≈ mean[2] .- (3/2+4)*r/sqrt(3)
    X[3,:] .+= [.07,.06]
    u[1:6:end] .= X*[1.,-2.]
    u[2:6:end] .= X*[.3,.5]
    @test prestress(X,u,mean,C) ≈ repeat(mean',4,1) atol=1e-13
end

@testset "CQUADR initial-stress work on a skew panel" begin
    kg = S._cquadr_geometric_stiffness
    a,b = [.8,.1],[.2,.4]
    X = [zeros(1,2); a'; (a+b)'; b']
    area = det([a b])
    e = normalize(a)
    n = [-e[2],e[1]]
    axial = repeat([e[1]^2 e[2]^2 e[1]*e[2]],4,1)
    shear = repeat([0. 0. -1.],4,1)
    K = kg(X,axial)
    @test K ≈ K' rtol=2e-14
    @test eigmin(Symmetric(K)) >= -1e-13opnorm(K)
    @test kg(X,2axial-3shear) ≈ 2K-3kg(X,shear) rtol=2e-14
    # In a uniaxial state only the two slopes transverse to the
    # loaded chord contribute, including the out-of-plane slope.
    along = zeros(24)
    across = zeros(24)
    along[1:6:end] .= e[1]*(X*e)
    along[2:6:end] .= e[2]*(X*e)
    across[1:6:end] .= n[1]*(X*e)
    across[2:6:end] .= n[2]*(X*e)
    across[3:6:end] .= 2*(X*e)
    @test norm(K*along) <= 1e-13opnorm(K)*norm(along)
    @test dot(across,K*across) ≈ 5area rtol=2e-14
    # For any combination of the resultants the normal displacement
    # recovers the full membrane tensor, here with gradient (2,-3).
    w = zeros(24)
    w[3:6:end] .= X*[2.,-3.]
    @test dot(w,kg(X,shear)*w) ≈ 12area rtol=2e-14
    # With a tapered planform and nonuniform preload the Gauss points
    # and nodal degrees of freedom both follow the corner permutation.
    X[3,:] .+= [.07,.06]
    N = [1. -.4 1.; -.7 2. .1; .1 .2 1.; .8 .6 -.3]
    Kt = kg(X,N)
    for start in 1:3
        order = circshift(collect(1:4),-start)
        dofs = [6(i-1)+k for i in order for k in 1:6]
        @test kg(X[order,:],N[order,:]) ≈ Kt[dofs,dofs] rtol=5e-14
    end
end

@testset "CQUADR consistent edge inertia" begin
    L,W = 1.2,.6
    X = [0. 0.; L 0.; L W; 0. W]
    rho, h = 2650., .004
    M = J.FEM.consistent_mass_quad4(X,rho,h; cquadr=true)
    @test isapprox(M,M';rtol=1e-14)
    @test eigmin(Symmetric(M)) >= -1e-13opnorm(M)
    v = zeros(24)
    v[6:6:end] .= 1
    @test norm(M*v) < 1e-13opnorm(M)
    # The two horizontal bubbles add in a uniform vertical translation.
    # Their integrated displacement per unit area is L/6.
    v[6:6:end] .= (1.,-1.,-1.,1.)
    y = zeros(24)
    y[2:6:end] .= 1
    @test dot(y,M*y) ≈ rho*h*L*W
    @test dot(y,M*v) ≈ rho*h*L*W*L/6
    @test dot(v,M*v) ≈ rho*h*L*W*(L/6)^2
    @test iszero(J.FEM.consistent_mass_quad4(X,rho,h)*v)
end

@testset "CQUADR bilinear pressure work" begin
    mktempdir() do dir
        path = joinpath(dir,"panel.bdf")
        write(path,"""SOL 101
        CEND
        BEGIN BULK
        GRID,1,,0.,0.,0.
        GRID,2,,2.,0.,0.
        GRID,3,,2.,1.,0.
        GRID,4,,0.,1.,0.
        MAT1,1,7.E10,,.3
        PSHELL,1,1,.01,1,1.,1
        CQUADR,1,1,1,2,3,4
        PLOAD4,2,1,0.,6.,6.,0.
        ENDDATA
        """)
        model = J.bdf_to_model(path)
        ids,X,ndof,_ = J._tacs_node_tables(model)
        force = zeros(ndof)
        apply!() = J.Solver.resolve_loads(model,2,1.,ids,Dict(),X,force)
        apply!()
        # p = 3x on the 2 by 1 panel. Integrate each linear nodal test field.
        @test [force[6ids[i]-3] for i in 1:4] ≈ [1.,2.,2.,1.]
        fill!(force,0.)
        model["backend"] = "tacs"
        @test_throws ArgumentError apply!()
        @test iszero(force)
        model["backend"] = "reference_parity"
        model["CSHELLs"]["1"]["TYPE"] = "CQUAD4"
        @test_throws ArgumentError apply!()
        @test iszero(force)
    end
end
@testset "CQUADR honours the selected structural backend" begin
    mktempdir() do dir
        deck = joinpath(dir,"panel.bdf")
        write(deck,"""SOL 101
        CEND
        SPC=1
        LOAD=2
        BEGIN BULK
        PARAM,COUPMASS,1
        PARAM,SNORM,0.
        GRID,1,,0.,0.,0.
        GRID,2,,1.,0.,0.
        GRID,3,,1.1,.6,0.
        GRID,4,,.1,.6,0.
        MAT1,1,7.E10,,.3,2700.
        PSHELL,1,1,.01,1,1.,1
        CQUADR,1,1,1,2,3,4
        SPC1,1,123456,1,4
        FORCE,2,3,0,100.,1.,0.,-1.
        ENDDATA
        """)
        m = J.bdf_to_model(deck)
        pop!(m,"backend",nothing)
        ref = withenv("JFEM_BACKEND"=>nothing) do
            J.solve_model(m)
        end
        tacs = withenv("JFEM_BACKEND"=>"tacs") do
            J.solve_model(m)
        end
        @test !haskey(m,"backend")
        @test ref["backend"] == "reference_parity"
        @test tacs["backend"] == "tacs_formulation"
        @test ref["formulation"]["cquadr"] != tacs["formulation"]["cquadr"]
        @test all(r -> !haskey(r,"backend_forced_by"),(ref,tacs))
        u(r) = r["subcases"][1]["raw_displacement"]
        @test !isapprox(u(ref),u(tacs))
        m["backend"] = "reference"
        withenv("JFEM_BACKEND"=>"tacs") do
            @test u(J.solve_model(m)) ≈ u(ref)
        end
        @test u(J.solve_model(J.TACSFormulationBackend(),m)) ≈ u(tacs)
        @test m["backend"] == "reference"
        m["backend"] = "tacs"
        @test u(J.solve_model(J.ReferenceParityBackend(),m)) ≈ u(ref)
        @test m["backend"] == "tacs"

        m["backend"] = "reference_parity"
        K,ids,X,ndof,R,_,graph,normals,_ = S.assemble_stiffness(m)
        el = m["CSHELLs"]["1"]
        @test Matrix(K) ≈ S._cquadr_operator(m,el,ids,X,R)[1]
        G = S.assemble_geometric_stiffness(m,ids,X,R,ndof,u(ref),normals,graph)
        @test Matrix(G) ≈ S._cquadr_geometric_operator(m,el,ids,X,R,u(ref))[1]
        @test !isapprox(Matrix(G),J._tacs_quad4_shell_geometric_stiffness_operator(m,el,ids,X,R,u(ref))[1])
        mass = S.assemble_mass(m,ids,X,R,ndof)
        mt = S.assemble_mass(merge(m,Dict("backend"=>"tacs")),ids,X,R,ndof)
        @test !isapprox(mass,mt)

        # The static adjoint must use the derivative of the selected
        # element, including the independent membrane and drilling terms.
        dv = Dict{String,Any}("type"=>"shell_thickness","pids"=>[1],"id"=>"T")
        z = sin.(1.:ndof)
        product = S.compute_dKdx_u(dv,m,ids,X,R,z,ndof)
        h = m["PSHELLs"]["1"]["T"]
        function action(t)
            q = deepcopy(m)
            q["PSHELLs"]["1"]["T"] = t
            return S._cquadr_operator(q,el,ids,X,R)[1] * z
        end
        step = 1e-4h
        @test product ≈ (action(h+step)-action(h-step))/(2step) rtol=2e-7
        @test m["PSHELLs"]["1"]["T"] == h
        @test S._buckling_full_sensitivity_fd_group_labels(dv,m,ids,X,R,z) == Set(["PID_1"])

        # A superposed ordinary quadrilateral must keep its own baseline
        # stiffness. Each element contributes once to the same grid DOFs.
        quad = merge(el,Dict("TYPE"=>"CQUAD4","ID"=>2))
        m["CSHELLs"] = Dict("2"=>quad)
        K4 = first(S.assemble_stiffness(m))
        m["CSHELLs"]["1"] = el
        both = first(S.assemble_stiffness(m))
        @test both ≈ K + K4
    end
end
end

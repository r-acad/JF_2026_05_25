using Test, WingFEGen, ForwardDiff

@testset "Spatial plate integrals preserve values and derivatives" begin
    W = WingFEGen
    D = [13.,2.,0.2,2.,9.,0.4,0.2,0.4,3.]
    modes = [(i,j) for i in 1:4 for j in 1:3]
    q = sin.(1:length(modes))
    cells = [(bounds=(0.,0.4,0.,1.),N=[1.,2.,-1.]),
             (bounds=(0.4,1.,0.,1.),N=[3.,1.,0.8])]
    tables = W.rf_plate_integrals(cells,modes)
    @test tables !== nothing
    @test W.rf_plate_integrals(cells,[(500,1)]) === nothing
    for (i,c) in enumerate(cells)
        direct(v)=W.rf_plate_geometric_quadratic(1.2,0.7,v,modes,q;bounds=c.bounds)
        cached(v)=W.rf_plate_geometric_quadratic(1.2,0.7,v,modes,q;bounds=c.bounds,integrals=tables,cell_index=i)
        @test cached(c.N)==direct(c.N)
        @test ForwardDiff.gradient(cached,c.N)==ForwardDiff.gradient(direct,c.N)
    end
    for scale in (1.,-2.)
        loads=[(bounds=c.bounds,N=scale*c.N) for c in cells]
        B,G=W._rf_plate_matrices(1.2,0.7,D,zeros(3),modes,loads,nothing)
        @test W.rf_plate_matrices(1.2,0.7,D,zeros(3),modes;cells=loads)==(B,G)
    end
    function integral(u)
        moving=[(bounds=(zero(u),u,zero(u),one(u)),N=cells[1].N)]
        @test W.rf_plate_integrals(moving,modes)===nothing
        W.rf_integrals(1,1,zero(u),u).ss
    end
    @test ForwardDiff.derivative(integral,0.4) ≈ sinpi(0.4)^2
end

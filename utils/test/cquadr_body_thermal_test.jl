module CQUADRBodyThermalFixture
using OpenJFEM, LinearAlgebra, Test
const J = OpenJFEM

@testset "CQUADR distributed work on rectangular and tapered panels" begin
    mktempdir() do dir
        path = joinpath(dir,"panel.bdf")
        write(path,"""SOL 101
        CEND
        BEGIN BULK
        PARAM,COUPMASS,1
        GRID,1,,0.,0.,0.
        GRID,2,,2.,0.,0.
        GRID,3,,2.,1.,0.
        GRID,4,,0.,1.,0.
        MAT1,1,100.,,.2,100.,.01,20.
        PSHELL,1,1,.1,1,1.,1
        CQUADR,1,1,1,2,3,4
        GRAV,10,,3.,1.,0.,0.
        TEMPD,11,22.
        TEMPD,12,20.
        TEMPP1,12,1,20.,12.
        PLOAD4,13,1,12.
        ENDDATA
        """)
        model = J.bdf_to_model(path)
        ids,X,ndof,_ = J._tacs_node_tables(model)
        function load(sid)
            f = zeros(ndof)
            apply! = sid in (10,13) ? J.Solver.resolve_loads : J.Solver.resolve_thermal_loads
            apply!(model,sid,1.,ids,Dict(),X,f)
            return [f[6ids[i]-6+j] for i in 1:4, j in 1:6]
        end
        # The edge displacement has mean 2/3 along the edge and 1/2
        # across the panel. Only vertical edges do work along x.
        gravity = load(10)
        @test gravity[:,1] ≈ fill(15.,4)
        @test gravity[:,6] ≈ [-2.5,-2.5,2.5,2.5]
        thermal = load(11)
        N = 100*.1*.01*2/.8
        @test thermal[:,1:2] ≈ N*[-.5 -1.; .5 -1.; .5 1.; -.5 1.]
        @test thermal[:,6] ≈ N*(2^2-1^2)/12*[-1.,1.,-1.,1.]
        gradient = load(12)
        M = 100*.1^3/12*.01*12/.8
        @test gradient[:,4:5] ≈ M*[1. -.5; 1. .5; -1. .5; -1. -.5]
        @test iszero(gradient[:,[1,2,3,6]])
        # Taper the panel to width 2-y. The integrated corner weights
        # are half the integrals of (1-y)(2-y) and y(2-y), respectively.
        X[ids[3],1] = 1.5
        X[ids[4],1] = 0.5
        @test load(13)[:,3] ≈ [5.,5.,4.,4.]
        @test load(10)[:,1] ≈ [12.5,12.5,10.,10.]
    end
end
end

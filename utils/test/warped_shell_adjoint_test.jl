using Test, OpenJFEM, JSON
using StaticArrays: SVector

@testset "Warped PSHELL thickness adjoint and explicit verification" begin
    mktempdir() do directory
        file=joinpath(directory,"warped.bdf")
        write(file,"""SOL 101
CEND
SUBCASE 1
  SPC = 1
  LOAD = 2
  STRESS = ALL
BEGIN BULK
GRID,1,,0.,0.,0.
GRID,2,,1.,0.,0.04
GRID,3,,1.,1.,-0.03
GRID,4,,0.,1.,0.
CQUAD4,1,7,1,2,3,4
MAT1,1,7.E10,,.3,2700.
PSHELL,7,1,.025,1,,1
SPC1,1,123456,1,4
FORCE,2,2,0,500.,0.,0.,-1.
FORCE,2,3,0,350.,0.,0.,-1.
ENDDATA
""")
        results=OpenJFEM.solve_model(OpenJFEM.bdf_to_model(file))
        dv=Dict{String,Any}("type"=>"shell_thickness","pids"=>[7],"id"=>"T")
        responses=[Dict("type"=>"von_mises","id"=>side,"surface"=>side,"eid"=>1)
            for side in ("bottom","top")]
        path=joinpath(directory,"adjoint.json")
        function solve()
            write(path,JSON.json(Dict("design_variables"=>[dv],"responses"=>responses)))
            OpenJFEM.solve_adjoint(results,path)
        end
        a=solve()
        info=a["path_diagnostics"]["T"]
        @test info["uses_captured_shell_tangent"]
        @test info["stiffness_replay_verified"]
        @test info["perturbed_solve_count"]==0
        S=OpenJFEM.Solver
        member=S.SizingVarData(:shell_thickness,1,7,0.025,2700.,0.)
        groups=[S.SizingGroupData("web",1,[member],0.025,[1],Dict(:shell_thickness=>[7]),2700.,0.)]
        specs=[Dict{String,Any}("type"=>"displacement","grid"=>grid,"dof"=>3) for grid in (2,3)]
        constraints=[Dict{String,Any}("family"=>:displacement,"spec"=>spec,"upper_bound"=>1.) for spec in specs]
        model=results["model"]
        @test S._grouped_warped_shells(results,model,groups)
        separate=[S._grouped_static_response_and_sensitivity(results,model,groups,:displacement,s) for s in specs]
        rows,_,gradient,_,weights=S._grouped_static_constraints_and_sensitivity(results,model,groups,constraints)
        @test [r["response_value"] for r in rows] ≈ first.(separate)
        @test gradient ≈ sum(weights[i]*last(separate[i]) for i in eachindex(weights))
        if Threads.nthreads()>1
            # Exercise deterministic gathering with a non-even last chunk.
            # Only recovery is repeated, without changing the solved model.
            fixture=copy(model)
            el=only(values(model["CSHELLs"]))
            fixture["CSHELLs"]=Dict(string(i)=>merge(el,Dict("ID"=>i)) for i in 1:1025)
            function recover(threaded)
                output=Dict{String,Any}(k=>Dict("quad4"=>Any[],"tria3"=>Any[])
                    for k in ("forces","forces_bilin","stresses","strains"))
                vm=Dict{Int,Float64}()
                withenv("JFEM_THREADED_SHELL_RECOVERY"=>string(threaded)) do
                    S.recover_shell_stresses!(fixture,results["id_map"],results["node_coords"],
                        results["node_R"],first(results["subcases"])["u_analysis"],
                        Dict{Int,SVector{3,Float64}}(),vm,output)
                end
                @test length(vm)==1025
                vm,output
            end
            @test isequal(recover(false),recover(true))
        end
        dv["method"]="full_response_fd"
        fd=solve()
        @test fd["path_diagnostics"]["T"]["perturbed_solve_count"]==2
        recovered=only(only(results["subcases"])["stresses"]["quad4"])
        for (face,key) in (("bottom","z1"),("top","z2"))
            @test a["response_values"][face] ≈ recovered[key]["von_mises"] rtol=1e-10
            @test a["sensitivities"][face]["T"]["PID_7"] ≈ fd["sensitivities"][face]["T"]["PID_7"] rtol=1e-4
        end
    end
end

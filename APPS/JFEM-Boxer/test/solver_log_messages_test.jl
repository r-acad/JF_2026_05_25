using Test, JSON
include(joinpath(@__DIR__,"..","..","..","src","pipeline_timings.jl"))

@testset "Analysis phase explanations preserve the machine-readable stream" begin
    mktempdir() do directory
        for (sol,meaning) in [(101,"deflects"), (103,"natural frequencies"), (63,"natural frequencies"),
                (105,"buckle"), (106,"accepted"), (200,"design"), (999,"input deck")]
            path=joinpath(directory,"solver.log")
            timings=Dict{String,Any}()
            open(path,"w") do io
                redirect_stdout(io) do
                    _pipeline_measure!(timings,"solve";solution=sol) do
                        for _ in 1:2
                            _pipeline_detail_measure!(() -> nothing,"factorization","Matrix factorization")
                        end
                    end
                end
            end
            lines=readlines(path)
            phases=filter(line->startswith(line,"[Phase] "),lines)
            @test length(phases)==2
            @test occursin(meaning,phases[1])&&occursin("matrix",phases[2])
            events=[JSON.parse(chopprefix(line,"[JFEM_PROGRESS] ")) for line in lines if startswith(line,"[JFEM_PROGRESS] ")]
            @test all(e->e["schema_version"]==1&&!isempty(e["description"]),events)
            @test count(e->e["resumed"],events)==2
            @test last(events)["state"]=="completed"&&haskey(last(events),"timing")
            @test only(filter(row->row["phase"]=="factorization",timings["solve"]["stages"]))["calls"]==2
        end
    end
end

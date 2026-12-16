# julia --project=. APPS/JFEM-Boxer/test/runtime_compatibility_test.jl
module BoxerRuntimeCompatibilityTests
using Test, TOML, SHA
include(joinpath(@__DIR__,"..","src","sensitivity_runtime.jl"))
const Bootstrap=WingFEGenBootstrap

@testset "Boxer minimum and serialized worker compatibility" begin
    @test !Bootstrap.runtime_compatible(v"1.12.99")
    @test Bootstrap.runtime_compatible(v"1.13.0")
    @test Bootstrap.runtime_compatible(v"1.13.5")
    @test Bootstrap.runtime_compatible(v"1.14.0")
    @test Bootstrap.runtime_compatible(v"2.0.0")
    mktempdir() do repo
        write(joinpath(repo,"Project.toml"),"[deps]\n")
        file=joinpath(repo,"Manifest.toml")
        write(file,"julia_version = \"1.13.1\"\nmanifest_format = \"2.0\"\n")
        withenv("JFEM_PACKAGE_ENV"=>nothing) do
            @test Bootstrap.requirements(repo;repo)==(1,13)
            @test Bootstrap.restart_if_needed(repo,"unused",String[];use_image=false)===nothing
            dependencies=sensitivity_runtime_requirements(repo)
            @test dependencies==Dict(file=>v"1.13.1")
            probe=path->(;version=VersionNumber(path),executable=path)
            for parent in (v"1.13.5",v"1.14.2")
                incompatible=["1.12.1","1.13.1","1.14.0","1.15.0"]
                @test_throws ArgumentError sensitivity_worker_runtime(repo;probe,
                    candidates=incompatible,parent_version=parent)
                runtime=sensitivity_worker_runtime(repo;probe,
                    candidates=[incompatible;string(parent)],parent_version=parent)
                @test only(runtime.command.exec)==string(parent)
                @test !runtime.metadata["runtime_switched"]
                @test runtime.metadata["manifest_sha256"]==bytes2hex(sha256(read(file)))
                @test isempty(runtime.sysimage_args)
            end
        end
    end
end

@testset "Selected manifest drives diagnostics in every worker" begin
    mktempdir() do repo
        write(joinpath(repo,"Project.toml"),"[deps]\n")
        write(joinpath(repo,"Manifest.toml"),"julia_version = \"1.12.0\"\n")
        name="Manifest-v$(VERSION.major).$(VERSION.minor).toml"
        lockfile=joinpath(repo,name)
        write(lockfile,"julia_version = \"1.13.5\"\n")
        withenv("JFEM_PACKAGE_ENV"=>nothing) do
            @test Bootstrap.runtime_manifest(repo)==lockfile
            @test sensitivity_runtime_requirements(repo)==Dict(lockfile=>v"1.13.5")
            @test Bootstrap.runtime_manifest_digest(repo)==bytes2hex(sha256(read(lockfile)))
        end
        prepared=mkpath(joinpath(repo,"prepared packages"))
        project=joinpath(prepared,"Project.toml")
        write(project,"manifest = \"explicit.toml\"\n")
        explicit=joinpath(prepared,"explicit.toml")
        write(explicit,"julia_version = \"1.14.0\"\n")
        for selected in (prepared,project)
            withenv("JFEM_PACKAGE_ENV"=>selected) do
                @test Bootstrap.runtime_manifest(repo)==explicit
                @test sensitivity_runtime_requirements(repo)==Dict(explicit=>v"1.14.0")
                @test Bootstrap.runtime_manifest_digest(repo)==bytes2hex(sha256(read(explicit)))
            end
        end
    end
end
end

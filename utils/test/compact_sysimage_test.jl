module CompactSysimageTests

using Test, TOML, Libdl
include(joinpath(@__DIR__, "..", "julia_tools", "install_julia_packages.jl"))
include(joinpath(@__DIR__, "..", "julia_tools", "compact_sysimage.jl"))
const Setup = JFEMPackageSetup
const Guard = Setup.Guard
const Prov = Setup.Provenance
const Compact = JFEMCompactImage
const GiB = Guard.GIB
const enough = (; available=32GiB, total=64GiB, commit=32GiB)
const middle = (; available=Guard.COMPACT_MINIMUM, total=16GiB, commit=16GiB)
const scarce = (; available=2GiB, total=8GiB, commit=10GiB)

@testset "Adaptive setup respects workload requests and memory" begin
    @test 2GiB < Guard.COMPACT_MINIMUM < Guard.MINIMUM_AVAILABLE
    @test Guard.choose_profile(enough)==:full
    @test Guard.choose_profile(middle)==:compact
    @test Guard.choose_profile(enough,:compact)==:compact
    @test Guard.choose_profile(middle,:full)==:full
    @test Guard.choose_profile(merge(enough,(;commit=Guard.COMPACT_MINIMUM)))==:compact
    @test Guard.check_memory(middle,:compact)===nothing
    @test_throws Guard.BuildUnavailable Guard.check_memory(middle,:full)
    @test_throws Guard.BuildUnavailable Guard.check_memory(nothing,:compact)
    @test_throws Guard.BuildUnavailable Guard.check_memory(scarce,:compact)
    @test_throws Guard.BuildUnavailable Guard.check_memory(merge(middle,(;available=Guard.COMPACT_MINIMUM-1,)),:compact)
    @test_throws Guard.BuildUnavailable Guard.check_memory(merge(middle,(;commit=GiB,)),:compact)
    @test_throws Guard.BuildUnavailable Guard.check_memory(merge(middle,(;commit=Guard.COMPACT_RESERVE-1,)),:compact;directory="running")
    @test Guard.check_memory(merge(middle,(;available=Guard.COMPACT_RESERVE,)),:compact;directory="running")===nothing
    @test_throws Guard.BuildUnavailable Guard.check_memory(merge(middle,(;available=Guard.COMPACT_RESERVE-1,)),:compact;directory="running")
    @test Setup.parse_options(String[])[:profile]==:auto
    @test Setup.parse_options(["--sysimage-profile=full"])[:profile]==:full
    @test Setup.parse_options(["--flags=JFEM_SUPPRESS_THREAD_HINT=1"])[:profile]==:full
    @test_throws ErrorException Setup.parse_options(["--sysimage-profile=compact","--flags=JFEM_SUPPRESS_THREAD_HINT=1"])
    @test_throws ErrorException Setup.parse_options(["--sysimage-profile=unknown"])
    @test_throws ErrorException Setup.parse_options(["--sysimage-profile=auto","--no-sysimage"])
    repo=Setup.repo_root()
    opts=Setup.parse_options(["--sysimage-profile=compact","--sysimage-threads=8","--offline"])
    withenv("JULIA_NUM_THREADS"=>"9","JULIA_IMAGE_THREADS"=>"9","OPENBLAS_NUM_THREADS"=>"7",
            "JFEM_SOL105_PRECOMPILE_BDF"=>"unrelated.bdf") do
        cmd=Setup.sysimage_command(repo,opts)
        @test "--threads=1" in cmd.exec
        @test any(endswith("compact_sysimage.jl"),cmd.exec)
        for setting in ["JULIA_NUM_THREADS=1","JULIA_NUM_PRECOMPILE_TASKS=1","JULIA_IMAGE_THREADS=1",
                        "JULIA_NUM_GC_THREADS=1","OPENBLAS_NUM_THREADS=1","JULIA_PKG_OFFLINE=true",
                        "JFEM_SOL105_PRECOMPILE_WORKLOAD=false"]
            @test setting in cmd.env
        end
        @test ENV["JULIA_NUM_THREADS"]=="9"
        @test !any(startswith("JFEM_SOL105_PRECOMPILE_BDF="),cmd.env)
        @test ENV["JFEM_SOL105_PRECOMPILE_BDF"]=="unrelated.bdf"
    end
    mktempdir() do directory
        image=joinpath(directory,"image.dll")
        opts=Setup.parse_options(["--sysimage="*image])
        for reading in (scarce,nothing,merge(enough,(;commit=GiB,)))
            buf=IOBuffer()
            @test Setup.prepare_shared_image(repo,opts;memory_probe=()->reading,io=buf)==:source
            @test occursin("normal Julia package loading",String(take!(buf)))
            @test isempty(readdir(directory))
        end
        never=Ref(false)
        @test Setup.prepare_shared_image(repo,opts;memory_probe=()->(never[]=true; nothing),
            checker=(args...)->(true,"current"),io=devnull)==:ready
        @test !never[]
        for (reading,script) in ((middle,"compact_sysimage.jl"),(enough,"deploy_fast.jl"))
            called=Ref(false)
            runner=cmd->begin
                @test any(endswith(script),cmd.exec)
                called[]=true
            end
            @test Setup.prepare_shared_image(repo,opts;memory_probe=()->reading,
                checker=(args...)->(called[],"probe"),runner,io=devnull)==:ready
        end
    end
end

@testset "Compact compiler stages Boxer separately and validates every package" begin
    mktempdir() do directory
        target=joinpath(directory,"candidate."*Libdl.dlext)
        @test :WingFEGen in Compact.required_packages()
        packages=[:OpenJFEM,:HTTP,:MsgPack,:JSON,:Pkg]
        function fake_compile(names;script,sysimage_path,incremental,include_transitive_dependencies,sysimage_build_args)
            @test names==packages && incremental && !include_transitive_dependencies
            @test strip(read(script,String))=="GC.gc(true)"
            @test all(arg->arg in sysimage_build_args.exec,["--compile=min","-O0","-g0"])
            @test any(startswith("--heap-size-hint="),sysimage_build_args.exec)
            @test sysimage_path==target
            write(sysimage_path,"fixture")
        end
        verified=Ref(false)
        Compact.build(target;compiler=fake_compile,probe=(path;project)->path==target,verify=cmd->begin
            @test "--sysimage="*target in cmd.exec
            @test all(p->string(p) in cmd.exec,packages)
            @test !("WingFEGen" in cmd.exec)
            @test any(occursin("import WingFEGen",s) && occursin("WingFEGen.default_params()",s) for s in cmd.exec)
            verified[]=true
        end)
        @test verified[]
        @test_throws ErrorException Compact.build(target;compiler=fake_compile)
        @test_throws ErrorException Compact.build(joinpath(directory,"missing");compiler=(a...;k...)->nothing,
            probe=(path;project)->false,verify=cmd->error("native probe must run first"))
    end
end

@testset "Compact receipt, upgrade and compiler diagnostics" begin
    mktempdir() do root
        mkpath(joinpath(root,"src"))
        write(joinpath(root,"src","example.jl"),"# source")
        write(joinpath(root,"Project.toml"),"[deps]\n")
        image=joinpath(root,"mock."*Libdl.dlext)
        write(image,"metadata only")
        Prov.write_sidecar(root,image,Prov.input_hashes(root),Prov.workload_hashes(String[],"");profile="compact")
        @test Prov.check_sysimage(root,image)==(true,"current")
        @test Prov.image_profile(image)=="compact"
        opts=Setup.parse_options(["--sysimage="*image])
        @test Setup.prepare_shared_image(root,opts;memory_probe=()->scarce,io=devnull)==:ready
        full=Setup.parse_options(["--sysimage="*image,"--sysimage-profile=full"])
        @test Setup.prepare_shared_image(root,full;memory_probe=()->middle,io=devnull)==:ready
        mktempdir() do other
            write(joinpath(other,"Project.toml"),"[deps]\n")
            withenv("JFEM_PACKAGE_ENV"=>other) do
                @test_throws ErrorException Setup.build_compact(root,opts,image,()->middle,devnull)
                @test !isdir(joinpath(root,"builds"))
                @test read(image,String)=="metadata only"
            end
        end
        @test Prov.check_sysimage(root,image)==(true,"current")
        julia=joinpath(Sys.BINDIR,Base.julia_exename())
        folder=Guard.run_build(`$julia --startup-file=no --threads=1 -e nothing`;
            log_root=root,profile=:compact,memory_probe=()->middle,sample_interval=.02)
        report=TOML.parsefile(joinpath(folder,"status.toml"))
        @test report["profile"]=="compact"
        @test report["minimum_available_bytes"]==Guard.COMPACT_MINIMUM
        @test report["lowest_available_bytes"]==middle.available
        @test report["lowest_commit_available_bytes"]==middle.commit
        if Sys.iswindows()
            @test report["peak_job_commit_bytes"]>0
        end
    end
end

end # module CompactSysimageTests

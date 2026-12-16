using Test, Pkg, Downloads, TOML, Sockets
include(joinpath(@__DIR__,"..","julia_tools","environment_setup.jl"))
const SetupEnvironment=JFEMEnvironmentSetup

@testset "Julia compatibility is independent of the manifest writer" begin
    root=normpath(joinpath(@__DIR__,"..",".."))
    for project in (root,joinpath(root,"APPS","JFEM-Boxer"))
        compat=Pkg.Types.semver_spec(TOML.parsefile(joinpath(project,"Project.toml"))["compat"]["julia"])
        @test v"1.12.99" ∉ compat
        @test_throws ErrorException SetupEnvironment.check_runtime(project;version=v"1.12.99")
        for version in (v"1.13.0",v"1.13.1",v"1.13.5",v"1.13.99",v"1.14.0",v"2.0.0")
            @test version in compat
            @test SetupEnvironment.check_runtime(project;version)===nothing
        end
    end
    mktempdir() do project
        write(joinpath(project,"Project.toml"),"[deps]\n")
        write(joinpath(project,"Manifest-v$(VERSION.major).$(VERSION.minor).toml"),
            "manifest_format = \"2.0\"\njulia_version = \"1.14.0\"\n[deps]\n")
        withenv("JFEM_PACKAGE_ENV"=>project) do
            @test SetupEnvironment.package_environment(root)==(project,true)
            @test SetupEnvironment.check_runtime(project;version=v"1.13.0")===nothing
        end
    end
end

@testset "Stalled package downloads get one scoped retry" begin
    stalled=Pkg.Types.PkgError("could not download https://pkg.julialang.org/registry/test\n"*
        "Exception: RequestError: HTTP/2 302 (Operation too slow. Less than 1 bytes/sec transferred the last 20 seconds)")
    @test SetupEnvironment.transient_download_error(stalled)
    @test SetupEnvironment.transient_download_error(ErrorException("RequestError: Connection timed out"))
    initial=Downloads.DOWNLOADER[]
    custom=Downloads.Downloader()
    custom.easy_hook=(_,_) -> nothing
    Downloads.default_downloader!(custom)
    try
        for parallel in (nothing,"1")
            withenv("JULIA_PKG_CONCURRENT_DOWNLOADS"=>parallel,
                    "JULIA_PKG_SERVER"=>"https://mirror.invalid","HTTPS_PROXY"=>"http://proxy.invalid") do
                log=IOBuffer()
                calls=Ref(0)
                status=SetupEnvironment.with_download_retry(;io=log) do
                    calls[]+=1
                    dl=Downloads.DOWNLOADER[]
                    @test dl !== custom && dl.ca_roots==custom.ca_roots
                    @test ENV["JULIA_PKG_SERVER"]=="https://mirror.invalid"
                    @test ENV["HTTPS_PROXY"]=="http://proxy.invalid"
                    if calls[]==1
                        @test get(ENV,"JULIA_PKG_CONCURRENT_DOWNLOADS",nothing)==parallel
                        throw(stalled)
                    end
                    @test ENV["JULIA_PKG_CONCURRENT_DOWNLOADS"]==something(parallel,"2")
                    :installed
                end
                @test status===:installed && calls[]==2
                @test occursin("Retrying once",String(take!(log)))
                @test Downloads.DOWNLOADER[]===custom
                @test get(ENV,"JULIA_PKG_CONCURRENT_DOWNLOADS",nothing)==parallel
            end
        end
        for (failure,attempts) in ((stalled,2),(InterruptException(),1),
                (ErrorException("RequestError: HTTP/2 302"),1),(ErrorException("RequestError: HTTP/2 403"),1),
                (ErrorException("RequestError: TLS certificate error"),1),
                (ErrorException("checksum mismatch"),1),(ErrorException("disk full"),1))
            calls=Ref(0)
            caught=try
                SetupEnvironment.with_download_retry(;io=devnull,servers=()) do
                    calls[]+=1
                    throw(failure)
                end
            catch e
                e
            end
            @test caught===failure && calls[]==attempts
            @test Downloads.DOWNLOADER[]===custom
        end
    finally
        Downloads.default_downloader!(initial)
    end
end

@testset "Temporary failures use healthy automatic routes and honor server settings" begin
    # Serve a failed request, a captive portal and a working Julia package
    # listing locally. These tests never require a public server or a registry.
    listener=listen(ip"127.0.0.1",0)
    base="http://127.0.0.1:$(getsockname(listener)[2])"
    index="/registry/23338594-aafe-5451-b93e-139f81909106/$(repeat("a",40))\n"
    requests=String[]
    task=@async begin
        while isopen(listener)
            socket=try accept(listener) catch
                isopen(listener) && rethrow()
                break
            end
            try
                path=split(readline(socket))[2]
                while !isempty(readline(socket)); end
                push!(requests,path)
                status=path=="/failed" ? "503 Service Unavailable" : "200 OK"
                body=path=="/good/registries" ? index : "<html>Login</html>"
                write(socket,"HTTP/1.1 $status\r\nConnection: close\r\nContent-Length: $(sizeof(body))\r\n\r\n$body")
            finally
                close(socket)
            end
        end
    end
    old_offline=Pkg.OFFLINE_MODE[]
    initial=Downloads.DOWNLOADER[]
    try
        Pkg.offline(false)
        withenv("NO_PROXY"=>"127.0.0.1","no_proxy"=>"127.0.0.1","JULIA_PKG_SERVER"=>nothing) do
            failure=try Downloads.download("$base/failed",devnull) catch e; e end
            @test failure isa Downloads.RequestError && failure.response.status==503
            @test SetupEnvironment.transient_download_error(failure)
            wrapped=Pkg.Types.PkgError("could not download https://pkg.julialang.org/registry/test\nException: $(sprint(showerror,failure))")
            servers=("$base/portal","$base/good")
            for configured in (nothing,"","https://mirror.invalid")
                withenv("JULIA_PKG_SERVER"=>configured) do
                    calls=Ref(0)
                    log=IOBuffer()
                    result=SetupEnvironment.with_download_retry(;io=log,servers) do
                        calls[]+=1
                        if calls[]==1
                            @test get(ENV,"JULIA_PKG_SERVER",nothing)==configured
                            throw(wrapped)
                        end
                        ENV["JULIA_PKG_SERVER"]
                    end
                    @test result==something(configured,"$base/good")
                    @test calls[]==2
                    @test get(ENV,"JULIA_PKG_SERVER",nothing)==configured
                end
            end
            @test requests==["/failed","/portal/registries","/good/registries"]
            attempts=Ref(0)
            @test_throws ErrorException SetupEnvironment.with_download_retry(;io=devnull,servers) do
                attempts[]+=1
                attempts[]==1 && throw(wrapped)
                error("disk full")
            end
            @test attempts[]==2 && !haskey(ENV,"JULIA_PKG_SERVER")
            @test !SetupEnvironment.transient_download_error(ErrorException("RequestError: HTTP/2 403 while requesting https://timeout.invalid/"))
            @test SetupEnvironment.transient_download_error(ErrorException("RequestError: connection reset by peer"))
            @test !SetupEnvironment.transient_download_error(ErrorException("checksum mismatch\nRequestError: connection reset"))
        end
    finally
        close(listener)
        wait(task)
        Downloads.default_downloader!(initial)
        Pkg.offline(old_offline)
    end
end

@testset "Registry-free setup and actionable offline failures" begin
    old_depots=copy(DEPOT_PATH)
    old_offline=Pkg.OFFLINE_MODE[]
    old_active=Base.active_project()
    try
        mktempdir() do tmp
            depot=mkpath(joinpath(tmp,"empty depot"))
            empty!(DEPOT_PATH)
            push!(DEPOT_PATH,depot)
            root=mkpath(joinpath(tmp,"test project"))
            project=joinpath(root,"Project.toml")
            manifest=joinpath(root,"Manifest.toml")
            write(project,"[deps]\n")
            header="manifest_format = \"2.0\"\njulia_version = \"$(VERSION)\"\n"
            write(manifest,header*"[deps]\n")
            Pkg.activate(root;io=devnull)
            withenv("JULIA_PKG_SERVER"=>"http://127.0.0.1:1","JFEM_PACKAGE_ENV"=>nothing,"JFEM_AUTO_INSTALL"=>"0") do
                Pkg.offline(false)
                for offline in (false,true)
                    SetupEnvironment.install_packages(;offline,io=devnull)
                    @test !Pkg.OFFLINE_MODE[]
                    @test !isdir(joinpath(depot,"registries"))
                end
                id="fe3f29fa-e722-4bf1-91a6-dcbe964c8d08"
                write(project,"[deps]\nMissingFixture = \"$id\"\n")
                write(manifest,header*"[[deps.MissingFixture]]\nuuid = \"$id\"\n"*
                    "git-tree-sha1 = \"$(repeat("a",40))\"\nversion = \"1.0.0\"\n")
                Pkg.offline(true)
                failure=try SetupEnvironment.install_packages(;update_registry=true,io=devnull) catch e; e end
                @test occursin("Offline setup",sprint(showerror,failure))
                @test Pkg.OFFLINE_MODE[]
                missing=try SetupEnvironment.ensure_environment(root;io=devnull) catch e; e end
                @test occursin("MissingFixture",sprint(showerror,missing))
                @test occursin("exit code 0",sprint(showerror,missing))
                @test !isdir(joinpath(depot,"registries"))
            end
        end
    finally
        empty!(DEPOT_PATH)
        append!(DEPOT_PATH,old_depots)
        Pkg.offline(old_offline)
        Pkg.activate(dirname(old_active);io=devnull)
    end
end

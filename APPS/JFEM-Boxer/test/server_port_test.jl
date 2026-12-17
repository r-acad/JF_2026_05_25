# From the shared project root:
# julia --project=. --startup-file=no APPS/JFEM-Boxer/test/server_port_test.jl
module BoxerServerPortTests

using Test, HTTP, WingFEGen
const W = WingFEGen
const HOST = "127.0.0.1"

function denied(port)
    # Windows WSAEACCES is normalized by Reseau before HTTP wraps it.
    cause = HTTP.HostResolvers.OpError("listen", "tcp", nothing, nothing,
        SystemError("bind", Base.Libc.EACCES))
    HTTP.ConnectError("$HOST:$port", cause)
end

function verify_live(server)
    port = HTTP.port(server)
    @test 1 <= port <= 65535
    response = HTTP.get("http://$HOST:$port/"; proxy=HTTP.ProxyConfig(), request_timeout=10)
    @test String(response.body) == "Boxer ready"
end

function stop_listener(server)
    HTTP.forceclose(server)
    wait(server)
end

@testset "Boxer loopback listener" begin
    router = HTTP.Router()
    HTTP.register!(router, "GET", "/", _ -> HTTP.Response(200, "Boxer ready"))
    @testset "Real occupied port" begin
        first = W._start_app_server(router, 0)
        try
            port = HTTP.port(first)
            other = W._start_app_server(router, port)
            try
                @test HTTP.port(other) != port
                verify_live(other)
                verify_live(first)
            finally
                stop_listener(other)
            end
        finally
            stop_listener(first)
        end
    end
    @testset "Reserved range, then a real OS-assigned listener" begin
        attempts = Int[]
        function blocked_range(handler, host, port; kwargs...)
            push!(attempts, port)
            @test host == HOST
            @test kwargs[:max_body_bytes] == 0 && kwargs[:read_timeout] == 0
            port == 0 || throw(denied(port))
            HTTP.serve!(handler, host, port; kwargs...)
        end
        server = W._start_app_server(router, 8080; serve=blocked_range)
        try
            @test attempts == [8080:8100; 0]
            verify_live(server)
        finally
            stop_listener(server)
        end
    end
    @testset "Preferred ports, bounds and errors" begin
        for failure in (denied(9000), SystemError("bind", Base.Libc.EACCES),
                        Base.IOError("listen", Base.UV_EADDRINUSE))
            retry(_, host, port; kwargs...) = port == 9000 ? throw(failure) : port
            @test W._start_app_server(router, 9000; serve=retry) == 9001
        end
        last(_, host, port; kwargs...) = port == 65535 ? throw(denied(port)) : port
        @test W._start_app_server(router, 65535; serve=last) == 0
        @test_throws ArgumentError W._start_app_server(router, -1)
        @test_throws ArgumentError W._start_app_server(router, 65536)
        for failure in (SystemError("open", Base.Libc.EACCES),
                        HTTP.ConnectError("$HOST:8080", SystemError("socket", Base.Libc.EACCES)),
                        Base.IOError("listen", Base.UV_EMFILE), InterruptException())
            fail_once(_, host, port; kwargs...) = port == 8080 ? throw(failure) : port
            caught = try
                W._start_app_server(router, 8080; serve=fail_once)
            catch e
                e
            end
            @test caught === failure
        end
        attempts = Int[]
        always_denied(_, host, port; kwargs...) = (push!(attempts, port); throw(denied(port)))
        @test_throws "automatic port selection" W._start_app_server(router, 0; serve=always_denied)
        @test attempts == [0]
        @test_throws "ports 8080 through 8100" W._start_app_server(router, 8080; serve=always_denied)
    end
end
end

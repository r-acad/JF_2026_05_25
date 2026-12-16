# Shared by root setup and the opt-in first-launch installer. Only stdlibs
# can be used until the locked package sources and artifacts are present.
import Downloads

# Let Pkg do the fetching, verification and registry publication. Try an
# official regional endpoint only if the automatic public route has failed.
const REGIONAL_SERVERS=("https://us-west.pkg.julialang.org","https://eu-central.pkg.julialang.org")
const RETRYABLE_STATUS=(408,500,502,503,504)

function transient_download_error(failure)
    failure isa InterruptException && return false
    if failure isa Downloads.RequestError
        failure.code==0 && return failure.response.status in RETRYABLE_STATUS
        # libcurl: DNS/connect, HTTP/2, partial transfer, timeout, empty
        # response, send/receive failures, HTTP/2 stream error.
        return failure.code in (6,7,16,18,28,52,55,56,92)
    end
    # Julia's Pkg can wrap several download failures in a single message.
    # Match the diagnostic, never a URL containing words such as "timeout".
    message=sprint(showerror,failure)
    occursin(r"(?i)checksum mismatch|hash mismatch|unable to verify download|certificate (?:verify|verification)|HTTP/\S+ (?:401|403|407)\b",message) && return false
    for line in eachsplit(message,'\n')
        occursin("RequestError:",line) || continue
        reason=first(split(line," while requesting ";limit=2))
        occursin(r"(?i)operation too slow|timed out|\btimeout\b|could not resolve host|failed to connect|connection (?:reset|refused)|empty reply|transfer closed|HTTP/2 (?:stream|framing)",reason) && return true
        status=match(r"(?i)(?:HTTP/\S+ |status )(\d{3})\b",reason)
        status!==nothing && parse(Int,status[1]) in RETRYABLE_STATUS && return true
    end
    false
end

function available_server(servers)
    for server in servers
        listing=IOBuffer()
        response=try
            Downloads.request("$server/registries";output=listing,timeout=8)
        catch failure
            failure isa Downloads.RequestError || rethrow()
            continue
        end
        # A captive portal can also return HTTP 200. Require General's
        # registry entry. Pkg obtains and verifies the actual archive itself.
        response.status==200 || continue
        occursin(r"(?m)^/registry/23338594-aafe-5451-b93e-139f81909106/[a-f0-9]{40}\r?$",String(take!(listing))) && return server
    end
    nothing
end

function with_setup_downloader(f;retry=false)
    # Pkg uses Downloads' default downloader. Keep existing CA roots and hooks
    # (including client certificates), and restore it even after cancellation.
    # Fall back to Pkg's defaults if a future Downloads changes its internals.
    if !isdefined(Downloads,:DOWNLOADER) || !isdefined(Downloads,:DOWNLOAD_LOCK) ||
            !isdefined(Downloads,:Curl) || !isdefined(Downloads.Curl,:CURLOPT_LOW_SPEED_TIME)
        return f()
    end
    curl=Downloads.Curl
    downloader=Downloads.Downloader()
    previous=lock(Downloads.DOWNLOAD_LOCK) do
        original=Downloads.DOWNLOADER[]
        if original!==nothing
            downloader.ca_roots=original.ca_roots
            downloader.easy_hook=original.easy_hook
        end
        hook=downloader.easy_hook
        downloader.easy_hook=function(easy,info)
            hook===nothing || hook(easy,info)
            curl.setopt(easy,curl.CURLOPT_LOW_SPEED_TIME,retry ? 120 : 90)
            if retry && isdefined(curl,:CURL_HTTP_VERSION_1_1)
                curl.setopt(easy,curl.CURLOPT_HTTP_VERSION,curl.CURL_HTTP_VERSION_1_1)
            end
        end
        Downloads.default_downloader!(downloader)
        original
    end
    try
        f()
    finally
        lock(Downloads.DOWNLOAD_LOCK) do
            Downloads.DOWNLOADER[]===downloader && Downloads.default_downloader!(previous)
        end
    end
end

function with_download_retry(f;io=stderr,servers=REGIONAL_SERVERS)
    # Respect even an explicitly empty server (direct mode). Never redirect
    # private mirrors, proxy credentials or failures from unrelated hosts.
    public_route=try
        return with_setup_downloader(f)
    catch failure
        transient_download_error(failure) || rethrow()
        !haskey(ENV,"JULIA_PKG_SERVER") && !Pkg.OFFLINE_MODE[] &&
            occursin("https://pkg.julialang.org/",sprint(showerror,failure))
    end
    println(io,"[Downloads] Temporary connection failure. Retrying once with HTTP/1.1 and a longer idle timeout.")
    flush(io)
    withenv("JULIA_PKG_CONCURRENT_DOWNLOADS"=>get(ENV,"JULIA_PKG_CONCURRENT_DOWNLOADS","2")) do
        with_setup_downloader(;retry=true) do
            server=public_route ? available_server(servers) : nothing
            server===nothing && return f()
            println(io,"[Downloads] The default Julia package route failed. Using $server for this retry.")
            flush(io)
            withenv(f,"JULIA_PKG_SERVER"=>server)
        end
    end
end

function install_packages(;io=stderr,offline=Pkg.OFFLINE_MODE[],update_registry=false)
    env=Pkg.Types.EnvCache()
    isfile(env.manifest_file) || error("Missing $(env.manifest_file). Extract the complete JFEM repository before running setup.")
    # Pkg bootstraps General before its cache check. In Julia 1.13.0 it
    # can even do this in offline mode. Validate the lock and return directly
    # on a cache hit, including for depots copied without a registry.
    for (name,uuid) in env.project.deps
        haskey(env.manifest,uuid) || error("Missing $name in $(env.manifest_file). Extract the complete JFEM repository.")
    end
    cached=isdefined(Pkg.Operations,:is_instantiated) &&
        applicable(Pkg.Operations.is_instantiated,env) && Pkg.Operations.is_instantiated(env)
    if offline && !cached
        error("Offline setup needs the recorded package sources and native artifacts. "*
            "Run root setup online first, or supply a complete Julia depot with JULIA_DEPOT_PATH.")
    end
    if cached && (offline || !update_registry)
        println(io,"[Packages] Recorded package sources and native artifacts are already available.")
        return (installed=false,server=get(ENV,"JULIA_PKG_SERVER",nothing))
    end
    println(io,"[Downloads] Installing packages and artifacts. Slow connections may take several minutes.")
    flush(io)
    server=with_download_retry(;io) do
        update_registry && Pkg.Registry.update(;io)
        Pkg.instantiate(;manifest=true,allow_autoprecomp=false,io)
        get(ENV,"JULIA_PKG_SERVER",nothing)
    end
    return (;installed=true,server)
end

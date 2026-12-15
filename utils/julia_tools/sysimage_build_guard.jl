"""Supervise an optional image build and retain memory for the running apps."""
module JFEMSysimageBuildGuard

using TOML
include("sysimage_memory.jl")
using .JFEMSysimageMemory: BasicJobLimits, JobIOCounters, ExtendedJobLimits,
    windows_commit_available, peak_job_commit, linux_cgroup_limits

const GIB = UInt64(1024)^3
const MINIMUM_AVAILABLE = 16GIB
const MINIMUM_RESERVE = 2GIB
const COMPACT_MINIMUM = 10GIB
const COMPACT_RESERVE = GIB

struct BuildUnavailable <: Exception
    reason::Symbol
    message::String
    directory::String
end

Base.showerror(io::IO, failure::BuildUnavailable) = print(io, failure.message)

function memory_snapshot()
    try
        available = UInt64(Sys.free_memory())
        total = UInt64(Sys.total_memory())
        total > 0 && available <= total || return nothing
        physical = (; available, total)
        bounded = something(linux_cgroup_limits(; physical), physical)
        return (; bounded..., commit=windows_commit_available())
    catch failure
        failure isa InterruptException && rethrow()
        return nothing
    end
end

function sample_memory(probe)
    try
        probe()
    catch failure
        failure isa InterruptException && rethrow()
        nothing
    end
end

gibibytes(bytes) = string(round(bytes / GIB; digits=1), " GiB")

function print_build_resources(io, directory)
    snapshot = memory_snapshot()
    isnothing(snapshot) || println(io, "Available physical memory: ", gibibytes(snapshot.available))
    commit = windows_commit_available()
    isnothing(commit) || println(io, "Available Windows commit headroom: ", gibibytes(commit))
    free_disk = try
        Base.Filesystem.diskstat(directory).available
    catch
        nothing
    end
    isnothing(free_disk) || println(io, "Available disk space on the image volume: ", gibibytes(free_disk))
end

# A compact build omits analysis traces. Keep the larger allowance for
# workloads that compile the solver, sensitivity, HTTP and VLM examples.
function minimum_available(profile)
    profile == :compact && return COMPACT_MINIMUM
    profile == :full && return MINIMUM_AVAILABLE
    throw(ArgumentError("Unknown sysimage profile $profile"))
end

memory_reserve(snapshot, profile=:full) = profile == :compact ? COMPACT_RESERVE :
    max(MINIMUM_RESERVE, snapshot.total ÷ 10)

function check_memory(snapshot, profile; directory="")
    starting = isempty(directory)
    isnothing(snapshot) && throw(BuildUnavailable(:memory_unknown,
        "Available memory could not be measured", directory))
    threshold = starting ? max(minimum_available(profile), memory_reserve(snapshot,profile)) :
        memory_reserve(snapshot,profile)
    stage = starting ? "Starting the $profile image" : "Continuing the $profile image"
    snapshot.available >= threshold || throw(BuildUnavailable(:low_memory,
        "$stage requires $(gibibytes(threshold)) available. Detected $(gibibytes(snapshot.available)).", directory))
    commit = get(snapshot,:commit,nothing)
    if !isnothing(commit) && commit < threshold
        throw(BuildUnavailable(:low_commit,
            "$stage requires $(gibibytes(threshold)) of commit headroom. Detected $(gibibytes(commit)).", directory))
    end
    nothing
end

function choose_profile(snapshot, requested=:auto)
    requested == :auto || return requested
    isnothing(snapshot) && return :compact  # run_build rejects unmeasurable memory
    commit = get(snapshot,:commit,nothing)
    required=max(MINIMUM_AVAILABLE,memory_reserve(snapshot))
    snapshot.available >= required && (isnothing(commit) || commit >= required) ?
        :full : :compact
end

mutable struct OwnedBuild
    process::Base.Process
    job::Ptr{Cvoid}
    group_id::Int32
end

function create_windows_job()
    job = ccall((:CreateJobObjectW, "kernel32"), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{UInt16}), C_NULL, C_NULL)
    job == C_NULL && error("Could not create an isolated image-build job")
    limits = ExtendedJobLimits(
        BasicJobLimits(0, 0, 0x2000, 0, 0, 0, 0, 0, 0),
        JobIOCounters(0, 0, 0, 0, 0, 0), 0, 0, 0, 0)
    configured = ccall((:SetInformationJobObject, "kernel32"), Cint,
        (Ptr{Cvoid}, Cint, Ref{ExtendedJobLimits}, UInt32), job, 9, limits, sizeof(limits))
    if configured == 0
        ccall((:CloseHandle, "kernel32"), Cint, (Ptr{Cvoid},), job)
        error("Could not configure image-build child cleanup")
    end
    job
end

function assign_windows_job(job, process)
    # AssignProcessToJobObject requires PROCESS_SET_QUOTA and PROCESS_TERMINATE.
    handle = ccall((:OpenProcess, "kernel32"), Ptr{Cvoid}, (UInt32, Cint, UInt32), 0x0101, 0, getpid(process))
    handle == C_NULL && error("Could not open the image-build process for isolation")
    try
        assigned = ccall((:AssignProcessToJobObject, "kernel32"), Cint,
            (Ptr{Cvoid}, Ptr{Cvoid}), job, handle)
        assigned != 0 || error("Could not isolate the image-build process tree")
    finally
        ccall((:CloseHandle, "kernel32"), Cint, (Ptr{Cvoid},), handle)
    end
end

function stop_unassigned_process(process)
    process_running(process) || return
    if Sys.iswindows()
        command = Cmd(`taskkill /PID $(getpid(process)) /T /F`; windows_hide=true)
        try
            run(pipeline(ignorestatus(command); stdout=devnull, stderr=devnull))
        catch
        end
        process_running(process) && kill(process)
    else
        kill(process)
    end
    try
        wait(process)
    catch
    end
end

function start_owned_build(command, log)
    job = Sys.iswindows() ? create_windows_job() : C_NULL
    process = nothing
    try
        isolated = Sys.iswindows() ? Cmd(command; windows_hide=true) : detach(command)
        process = run(pipeline(ignorestatus(isolated); stdout=log, stderr=log); wait=false)
        group_id = getpid(process)
        Sys.iswindows() && assign_windows_job(job, process)
        OwnedBuild(process, job, group_id)
    catch
        process === nothing || stop_unassigned_process(process)
        job == C_NULL || ccall((:CloseHandle, "kernel32"), Cint, (Ptr{Cvoid},), job)
        rethrow()
    end
end

function close_owned_build!(owned)
    if Sys.iswindows()
        if owned.job != C_NULL
            ccall((:CloseHandle, "kernel32"), Cint, (Ptr{Cvoid},), owned.job)
            owned.job = C_NULL
        end
    else
        # The detached command owns this process group, including compiler
        # descendants that could survive an early exit of the builder itself.
        ccall(:kill, Cint, (Cint, Cint), -owned.group_id, Base.SIGTERM)
        sleep(0.1)
        ccall(:kill, Cint, (Cint, Cint), -owned.group_id, Base.SIGKILL)
    end
    try
        wait(owned.process)
    catch
    end
end

"""Run one owned compiler tree, stopping it if available memory becomes low."""
function run_build(command; log_root, memory_probe=memory_snapshot, profile=:full,
                   sample_interval=profile == :compact ? 0.25 : 1.)
    initial = sample_memory(memory_probe)
    check_memory(initial,profile)
    mkpath(log_root)
    directory = mktempdir(log_root; prefix="setup_", cleanup=false)
    log_path = joinpath(directory, "compiler.log")
    status = Dict{String,Any}("status"=>"starting", "initial_available_bytes"=>initial.available,
        "profile"=>string(profile), "lowest_available_bytes"=>initial.available,
        "minimum_available_bytes"=>minimum_available(profile), "reserve_bytes"=>memory_reserve(initial,profile))
    if !isnothing(get(initial,:commit,nothing))
        status["initial_commit_available_bytes"] = status["lowest_commit_available_bytes"] = initial.commit
    end
    started = time()
    owned = nothing
    try
        open(log_path, "w") do log
            owned = start_owned_build(command, log)
            status["builder_pid"] = owned.group_id
            status["status"] = "running"
            while process_running(owned.process)
                current = sample_memory(memory_probe)
                if !isnothing(current)
                    status["lowest_available_bytes"] = min(status["lowest_available_bytes"],current.available)
                    if !isnothing(get(current,:commit,nothing))
                        status["lowest_commit_available_bytes"] = min(get(status,"lowest_commit_available_bytes",current.commit),current.commit)
                    end
                end
                check_memory(current,profile; directory)
                sleep(sample_interval)
            end
            success(owned.process) || throw(BuildUnavailable(:compiler_failed,
                "The image compiler stopped with exit code $(owned.process.exitcode)", directory))
            status["status"] = "complete"
        end
    catch failure
        status["status"] = "stopped"
        status["message"] = sprint(showerror, failure)
        failure isa InterruptException && rethrow()
        failure isa BuildUnavailable && rethrow()
        throw(BuildUnavailable(:compiler_failed, sprint(showerror, failure), directory))
    finally
        if owned !== nothing
            peak = peak_job_commit(owned.job)
            isnothing(peak) || (status["peak_job_commit_bytes"] = peak)
            close_owned_build!(owned)
        end
        status["elapsed_seconds"] = time() - started
        open(joinpath(directory, "status.toml"), "w") do io
            TOML.print(io, status)
        end
    end
    directory
end

end

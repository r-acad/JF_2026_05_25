"""Resource counters used during optional JFEM sysimage creation."""
module JFEMSysimageMemory

# MEMORYSTATUSEX. ullAvailPageFile measures the caller's remaining commit
# headroom, which can run out independently of physical memory on Windows.
struct WindowsMemoryStatus
    length::UInt32
    load::UInt32
    physical_total::UInt64
    physical_available::UInt64
    commit_limit::UInt64
    commit_available::UInt64
    virtual_total::UInt64
    virtual_available::UInt64
    extended_virtual_available::UInt64
end

function windows_commit_available()
    Sys.iswindows() || return nothing
    info = Ref(WindowsMemoryStatus(sizeof(WindowsMemoryStatus),0,0,0,0,0,0,0,0))
    ok = ccall((:GlobalMemoryStatusEx,"kernel32"), Cint, (Ref{WindowsMemoryStatus},), info)
    ok == 0 ? nothing : info[].commit_available
end

# JOBOBJECT_EXTENDED_LIMIT_INFORMATION uses pointer-sized SIZE_T/ULONG_PTR.
struct BasicJobLimits
    process_time::Int64
    job_time::Int64
    flags::UInt32
    minimum_working_set::UInt
    maximum_working_set::UInt
    active_process_limit::UInt32
    affinity::UInt
    priority_class::UInt32
    scheduling_class::UInt32
end

struct JobIOCounters
    read_operations::UInt64
    write_operations::UInt64
    other_operations::UInt64
    read_bytes::UInt64
    write_bytes::UInt64
    other_bytes::UInt64
end

struct ExtendedJobLimits
    basic::BasicJobLimits
    io::JobIOCounters
    process_memory::UInt
    job_memory::UInt
    peak_process_memory::UInt
    peak_job_memory::UInt
end

"""Peak committed bytes of the entire owned Windows job, including exited children."""
function peak_job_commit(job::Ptr{Cvoid})
    Sys.iswindows() && job != C_NULL || return nothing
    info = Ref{ExtendedJobLimits}()
    ok = ccall((:QueryInformationJobObject,"kernel32"), Cint,
        (Ptr{Cvoid}, Cint, Ref{ExtendedJobLimits}, UInt32, Ptr{UInt32}),
        job, 9, info, sizeof(ExtendedJobLimits), C_NULL)
    ok == 0 ? nothing : UInt64(info[].peak_job_memory)
end

# Standard Linux hierarchy locations. A v1 memory controller takes precedence
# on hybrid systems. Inside a cgroup namespace the mount root may be the leaf.
function memory_hierarchy(root, membership)
    unified = nothing
    for line in readlines(membership)
        fields = split(line, ':'; limit=3)
        length(fields)==3 || continue
        if "memory" in split(fields[2], ',')
            return (joinpath(root,"memory"), fields[3], "memory.limit_in_bytes", "memory.usage_in_bytes")
        elseif fields[1]=="0" && isempty(fields[2])
            unified = (root, fields[3], "memory.max", "memory.current")
        end
    end
    unified
end

"""Bound physical RAM by each finite cgroup ancestor's limit and remaining bytes.

Returns nothing when no finite limit is visible. The caller retains the
ordinary system memory reading on unsupported platforms or unreadable files.
"""
function linux_cgroup_limits(; root=nothing, membership="/proc/self/cgroup", physical=nothing)
    Sys.islinux() || root !== nothing || return nothing
    try
        hierarchy = memory_hierarchy(something(root,"/sys/fs/cgroup"),membership)
        hierarchy === nothing && return nothing
        base, path, limit_name, usage_name = hierarchy
        parts = split(path, '/'; keepempty=false)
        # Paths outside the visible namespace cannot be followed above its mount.
        ".." in parts && empty!(parts)
        available = UInt64(physical === nothing ? Sys.free_memory() : physical.available)
        total = UInt64(physical === nothing ? Sys.total_memory() : physical.total)
        constrained = false
        for n in 0:length(parts)
            directory = joinpath(base,parts[1:n]...)
            file = joinpath(directory,limit_name)
            isfile(file) || continue
            raw = strip(read(file,String))
            raw == "max" && continue
            limit = parse(UInt64,raw)
            # v1 represents an unlimited counter by a page-rounded LONG_MAX.
            limit_name == "memory.limit_in_bytes" && limit >= UInt64(1)<<60 && continue
            used = parse(UInt64,strip(read(joinpath(directory,usage_name),String)))
            total = min(total,limit)
            available = min(available,limit-min(limit,used))
            constrained = true
        end
        constrained ? (; available, total) : nothing
    catch err
        err isa InterruptException && rethrow()
        nothing
    end
end

end

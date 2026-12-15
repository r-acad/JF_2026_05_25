module SysimageMemoryTests

using Test
include(joinpath(@__DIR__,"..","julia_tools","sysimage_memory.jl"))
const MemoryCounters = JFEMSysimageMemory

@testset "Windows commit headroom and job peak" begin
    @test MemoryCounters.peak_job_commit(C_NULL) === nothing
    if Sys.iswindows()
        @test MemoryCounters.windows_commit_available() isa UInt64
        @test sizeof(MemoryCounters.WindowsMemoryStatus)==64
        Sys.WORD_SIZE==64 && @test sizeof(MemoryCounters.ExtendedJobLimits)==144
        job = ccall((:CreateJobObjectW,"kernel32"), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{UInt16}), C_NULL, C_NULL)
        @test job != C_NULL
        try
            @test MemoryCounters.peak_job_commit(job) === UInt64(0)
        finally
            ccall((:CloseHandle,"kernel32"), Cint, (Ptr{Cvoid},), job)
        end
    else
        @test MemoryCounters.windows_commit_available() === nothing
    end
end

@testset "Linux memory limits bound the host and respect stricter ancestors" begin
    mktempdir() do root
        membership = joinpath(root,"membership")
        physical = (available=UInt64(60),total=UInt64(100))
        sample() = MemoryCounters.linux_cgroup_limits(;root,membership,physical)
        @test sample() === nothing
        write(membership,"0::/jobs/build\n")
        write(joinpath(root,"memory.max"),"max\n")
        @test sample() === nothing
        parent = mkpath(joinpath(root,"jobs"))
        leaf = mkpath(joinpath(parent,"build"))
        write(joinpath(parent,"memory.max"),"80\n")
        write(joinpath(parent,"memory.current"),"75\n")
        write(joinpath(leaf,"memory.max"),"40\n")
        write(joinpath(leaf,"memory.current"),"7\n")
        @test sample() === (available=UInt64(5),total=UInt64(40))
        write(joinpath(leaf,"memory.current"),"44\n")
        @test sample().available === UInt64(0)
        write(joinpath(leaf,"memory.current"),"unreadable")
        @test sample() === nothing
        write(membership,"0::/\n")
        write(joinpath(root,"memory.max"),"200")
        write(joinpath(root,"memory.current"),"10")
        @test sample() === physical
        write(membership,"0::/\n4:cpu,memory:/worker\n")
        legacy = mkpath(joinpath(root,"memory","worker"))
        write(joinpath(legacy,"memory.limit_in_bytes"),"9223372036854771712")
        @test sample() === nothing
        write(joinpath(legacy,"memory.limit_in_bytes"),"55")
        @test sample() === nothing
        write(joinpath(legacy,"memory.usage_in_bytes"),"12")
        @test sample() === (available=UInt64(43),total=UInt64(55))
    end
end

end # module SysimageMemoryTests

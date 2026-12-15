# Private build subprocess for setup. The supervisor owns publication.
module JFEMCompactImage

using PackageCompiler
include("shared_image_packages.jl")
include("runtime_images.jl")

function build(candidate; compiler=PackageCompiler.create_sysimage,
               probe=JFEMRuntimeImages.image_loadable, verify=run)
    ispath(candidate) && error("Use a fresh candidate path for compact image creation")
    root=normpath(joinpath(@__DIR__,"..",".."))
    project=Base.active_project()
    project!==nothing && realpath(dirname(project))==realpath(root) ||
        error("Use the repository project for the compact image")
    # Compile Boxer separately against the finished image. Combining its
    # VortexLattice dependency graph with the solver in one native emission
    # reached over 10 GiB of commit in interrupted Windows builds.
    packages=filter(!=(:WingFEGen), required_packages())
    # Keep PackageCompiler's own cache preparation. Fresh depots need its
    # --pkgimages=no caches for packages such as HDF5 and LinearSolve.
    # Collect after the imports and before native emission.
    script=joinpath(dirname(candidate),"compact_gc.jl")
    write(script,"GC.gc(true)\n")
    println("Compact image packages: ",join(string.(packages),", "))
    flush(stdout)
    compiler(packages; sysimage_path=candidate,script,incremental=true,
        include_transitive_dependencies=false,
        sysimage_build_args=`--compile=min -O0 -g0 --heap-size-hint=1600M`)
    probe(candidate;project=root) || error("Compact image failed its native-library check")
    # Check what the image actually contains before any further imports.
    # Build Boxer's normal package cache with this image as the base now,
    # so the first interactive launch can reuse the result.
    check=raw"""
        for name in ARGS
            id=Base.identify_package(name)
            id!==nothing && haskey(Base.loaded_modules,id) || error("Missing package in image: "*name)
        end
        import WingFEGen
        isempty(WingFEGen.default_params()) && error("Boxer initialization failed")
        """
    executable=JFEMRuntimeImages.bare_julia()
    names=string.(packages)
    println("Preparing the Boxer package cache against the compact image.")
    flush(stdout)
    verify(`$executable --project=$root --startup-file=no --history-file=no --threads=1 --sysimage=$candidate -e $check $names`)
    println("Verified compact image and Boxer in a fresh Julia process.")
end

if abspath(PROGRAM_FILE)==abspath(@__FILE__)
    build(only(ARGS))
end

end

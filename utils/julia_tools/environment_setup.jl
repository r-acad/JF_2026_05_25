module JFEMEnvironmentSetup
include("compilation_defaults.jl")
using Pkg
include("package_installation.jl")

function check_runtime(project;version=VERSION)
    # The manifest's julia_version records which Julia wrote the dependency lock.
    # Runtime-specific binary compatibility is checked by sysimage_provenance.
    version >= v"1.13.0" && return nothing
    error("JFEM requires Julia 1.13 or newer. Running Julia $version for $project. "*
        "Install a current Julia release or set JFEM_JULIA to its executable, then rerun root setup.")
end

function missing_sources(dependencies=Pkg.dependencies())
    missing=String[]
    for info in values(dependencies)
        source=info.source
        (source isa AbstractString && isdir(source)) || push!(missing,info.name)
    end
    sort!(missing)
end

"""Choose package metadata separately from solver source when explicitly set.

JFEM_PACKAGE_ENV is an already prepared Project/Manifest directory. It never
triggers installation and must not be confused with the package depot.
"""
function package_environment(project)
    root=abspath(project)
    configured=strip(get(ENV,"JFEM_PACKAGE_ENV",""))
    isempty(configured)&&return (root,false)
    selected=abspath(expanduser(configured))
    isfile(selected)&&(selected=dirname(selected))
    isfile(joinpath(selected,"Project.toml"))||error("JFEM_PACKAGE_ENV must contain an existing Project.toml: $selected")
    Base.project_file_manifest_path(joinpath(selected,"Project.toml"))===nothing &&
        error("JFEM_PACKAGE_ENV must contain its prepared Manifest.toml: $selected")
    return (selected,true)
end

"""Check dependencies before app imports, without changing prepared metadata.
JFEM_AUTO_INSTALL=1 also checks and repairs native artifacts after an interrupted
installation. A shared image is optional. An explicit JFEM_PACKAGE_ENV
uses its recorded versions and existing depot exclusively, even if automatic
installation was enabled elsewhere."""
function ensure_environment(project;io=stderr)
    configure_compilation_defaults!()
    project=abspath(project)
    isfile(joinpath(project,"Project.toml")) || error("Project.toml missing from $project")
    selected,prepared=package_environment(project)
    check_runtime(selected)
    Pkg.activate(selected;io=devnull)
    if prepared
        # The prepared graph supplies cached dependency versions. The source
        # checkout remains on the stack for OpenJFEM and bundled local apps.
        # Pkg.activate alone would not make the source package discoverable.
        empty!(LOAD_PATH)
        append!(LOAD_PATH,unique([selected,project,"@stdlib"]))
        ENV["JULIA_LOAD_PATH"]=join(LOAD_PATH,Sys.iswindows() ? ';' : ':')
    elseif lowercase(strip(get(ENV,"JFEM_AUTO_INSTALL","0"))) in ("1","true","yes","on")
        # A previous install may have fetched all sources but only some native
        # artifacts. Leave the more expensive artifact check to opt-in launches.
        try
            return install_packages(;io).installed
        catch failure
            failure isa InterruptException && rethrow()
            error("Automatic package installation failed: $(sprint(showerror,failure)). "*
                "Check network/proxy access and folder permissions, then rerun setup.cmd, setup.sh or setup.command at the repository root.")
        end
    elseif Base.project_file_manifest_path(Base.active_project())===nothing
        error("Missing Manifest.toml for $selected. Extract the complete JFEM repository before running setup.")
    end
    missing=missing_sources()
    if isempty(missing)
        prepared&&println(io,"JFEM: using existing package environment ",selected)
        return false
    end
    if prepared
        error("The prepared environment at $selected requests package source trees absent from the active depots: "*
            join(missing,", ")*". Depots: "*join(DEPOT_PATH,", ")*
            ". Use its matching hydrated depot/Manifest; nothing was installed, resolved or updated.")
    end
    setup=Sys.iswindows() ? ".\\setup.cmd" : Sys.isapple() ? "bash setup.command" : "bash setup.sh"
    sample=join(first(missing,5),", ")*(length(missing)>5 ? ", ..." : "")
    error("Shared package installation is incomplete. Missing Julia packages: $(length(missing)) ($sample).\n"*
        "Run $setup from $project as this user and wait for exit code 0 before launching.\n"*
        "If a download failed, check network/proxy access and rerun setup. Existing downloads are reused.\n"*
        "Julia $VERSION, package depot $(first(DEPOT_PATH)). The sysimage is optional.")
end
end

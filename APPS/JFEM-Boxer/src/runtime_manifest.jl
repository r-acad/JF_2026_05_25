# Shared by the application bootstrap and standalone worker entry points.
# Resolve the same versioned, explicitly configured or workspace manifest
# Julia selects. A prepared package environment can supply the dependencies
# while --project still identifies the repository's local source packages.
import SHA

function runtime_manifest(repo)
    configured=strip(get(ENV,"JFEM_PACKAGE_ENV",""))
    path=abspath(isempty(configured) ? repo : expanduser(configured))
    project=isfile(path) ? dirname(path) : path
    for name in ("JuliaProject.toml","Project.toml")
        file=joinpath(project,name)
        isfile(file) && return Base.project_file_manifest_path(file)
    end
    # Allow dependency-free bootstrap discovery before a checkout is complete.
    fallback=joinpath(project,"Manifest.toml")
    isfile(fallback) ? fallback : nothing
end

function runtime_manifest_digest(repo)
    manifest=runtime_manifest(repo)
    isnothing(manifest) ? "" : bytes2hex(SHA.sha256(read(manifest)))
end

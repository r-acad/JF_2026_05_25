# Both setup profiles must support the same direct packages. Keep this list
# usable without loading application code into the build supervisor.
const SHARED_PACKAGES = [:OpenJFEM, :HTTP, :MsgPack, :JSON, :WingFEGen, :Pkg]

function required_packages(; find_package=Base.find_package)
    for package in SHARED_PACKAGES
        find_package(String(package)) === nothing &&
            error("Shared sysimage requires $package; run setup in the complete repository")
    end
    return copy(SHARED_PACKAGES)
end

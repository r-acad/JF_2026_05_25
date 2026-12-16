# Install and run JFEM

**For a fresh installation, run the shared setup at the repository root first:** [`setup.cmd`](../setup.cmd) on Windows, `bash setup.sh` on Linux, or `bash setup.command` on macOS. It installs shared packages and automatically reuses or builds a compatible Julia image when resources permit. If memory is insufficient or the build fails, setup continues without the image. Wait for setup to finish, then launch an app.

**Already have a prepared Linux package environment and hydrated depot?** Use
[Already prepared Linux packages](Linux/README.md#already-prepared-linux-packages)
for source-mode launch and an optional local image build from cached dependencies.
Keep the complete repository and your matching prepared package records.

Each operating-system folder contains application shortcuts and a guide covering installation, repair and offline use. There are no app-specific installers.

Already have Julia from another course or an earlier JFEM download? Check its
version first. Your OS guide explains version selection, cached-package reuse
and updates without deleting your Studies or reinstalling Julia unnecessarily.

| System | Open this guide |
| --- | --- |
| Windows | [Windows/README.md](Windows/README.md) |
| Linux | [Linux/README.md](Linux/README.md) |
| macOS | [Mac/README.md](Mac/README.md) |

Use the complete extracted repository in a writable location. Normal setup gives all apps
the root Project/Manifest. Setup handles image selection and available-memory
checks automatically. Apps use ordinary Julia loading when no compatible image
is available; first use may compile, with the same application features.
These shortcuts forward to
the `Windows/`, `Linux/` and `Mac/` launchers inside each [app folder](../APPS/README.md).

After installation, Boxer, PANDEATOR and the results viewer run offline.
Babylon.js and the browser libraries are included in the download; no CDN or
browser cache is required. Setup checks the bundled files and their checksums.
Rendering prefers **WebGPU** when the browser and graphics driver support it;
otherwise the app uses **WebGL** and shows the fallback reason. The required
WebGPU shader compilers are bundled too. Boxer reports its renderer under
**Display / Environment** and in **Log**; the other viewers show it on screen.
The Results-viewer launcher starts a small local server for WebGPU; it loads
only browser assets, without loading the FE solver. Keep its console open while
viewing results. Opening `APPS/JFEM_results_viewer/postv11.html` directly remains
available as an offline WebGL fallback without Julia.
Keep the complete repository together. Downloading new UIUC airfoils still
requires internet; local files and profiles embedded in a Study work offline.
For installation on a disconnected computer, follow your operating system's
**Offline use** instructions to transfer Julia's package and artifact cache too.

[Illustrated installation PDF](jfem_2026_installation_guide.pdf) ·
[Solver commands and automation](../utils/julia_tools/README.md) ·
[Application user guides](../Reference_documentation/README.md)

## Package downloads

Use Julia **1.13.0 or newer** for setup and launch. The version in
`Manifest.toml` identifies the Julia release that recorded the packages.
Keep that file. After a Julia upgrade, run setup again so it can check the
packages and the compatibility of any existing image.

The first installation needs a connection to Julia's package service or a
complete local cache. If a transfer stalls during a redirect, the log can
show **HTTP/2 302** with **Operation too slow**. Setup allows 90 seconds of
inactivity. If Julia reports a timeout, a dropped connection or a temporary
server error, setup retries once over HTTP/1.1 with a 120-second idle limit
and fewer simultaneous transfers by default.

When the default public service fails, setup checks Julia's regional servers
for the General registry and can use a responding server for the rest of
that run. The installer preserves explicit `JULIA_PKG_SERVER` settings,
including direct mode, and keeps certificate and package integrity checks
enabled. No system settings are changed.

If setup exits with an error, check HTTPS access to `pkg.julialang.org`
and its redirected hosts or use the package mirror approved for your network
via `JULIA_PKG_SERVER`. Keep your package cache. Rerun the root installer as
the same user and wait for exit code 0. On Windows, use
`.\setup.cmd --no-sysimage` in PowerShell to install and verify the packages
without building the optional image. Rerunning setup also repairs incomplete
native library downloads. Use `--offline` only with a complete cache.

Ordinary app startup leaves installation to root setup. Sites that already
enable `JFEM_AUTO_INSTALL=1` also get package and native library repair at
startup. A prepared `JFEM_PACKAGE_ENV` always stays read-only.

> **Fresh installation:** run `bash setup.sh` from the repository root first. For an already hydrated package environment, use [Already prepared Linux packages](#already-prepared-linux-packages) instead. Setup handles image builds and low-memory fallback automatically; this folder contains application shortcuts only.

# JFEM on Linux

## Install once

1. Run `julia --version` in a new terminal if Julia is already installed.
   Use **Julia 1.13 or newer**. Any 1.13 patch release works.
   If necessary, download a current release for your processor architecture from
   [Julia downloads](https://julialang.org/downloads/manual-downloads/) and make
   `julia` available on PATH. For an older installation, see **Repair and updates**.
2. Download and extract the complete repository to a writable directory.
3. Open a terminal at the repository root and run:

   ```bash
   bash setup.sh
   ```

Stay online until setup succeeds. It installs one shared root package environment
and automatically reuses/builds a compatible image when resources permit.
A build can take an hour or longer; keep the console open. Low memory or an
image-build failure selects ordinary Julia loading and setup continues. Then
launch an app; first use may compile when no image is available.

## Launch an app

From this Linux folder, run the matching command:

| Command | Opens |
| --- | --- |
| `bash JFEM-Boxer.sh` | Lifting-surface modeling and analysis. |
| `bash PANDEATOR.sh` | Stiffened-panel modeling and analysis. |
| `bash Results-viewer.sh` | Existing `.jfem` results through a lightweight local server; WebGPU preferred. |
| `bash JFEM-solver.sh` | A deck chooser, or a terminal prompt if no dialog tool is available. |

You can pass a deck directly: `bash JFEM-solver.sh '/path/to/model.bdf'`.
The app-owned launchers are also available in `APPS/<app>/Linux/`. Keep the Boxer/PANDEATOR/results-viewer terminal open while
using the local browser app; press **Ctrl+C** there to stop it.
The results-viewer server loads only browser assets, not the FE solver. If Julia
is unavailable, the launcher opens the offline WebGL viewer directly. Opening
`APPS/JFEM_results_viewer/postv11.html` directly provides the same fallback.

Run the setup/repair commands below from the **repository root**: the directory
containing `Project.toml`, `Manifest.toml` and `setup.sh`.

## Repair and updates

- **An older Julia is already installed:** if you use Juliaup, run
  `juliaup status`, `juliaup add 1.13`, then `juliaup default 1.13`.
  The last command changes the default Julia for your other projects too.
  Reopen the terminal and confirm `julia --version` before `bash setup.sh`.
  Without Juliaup, install 1.13 or newer alongside the older version using step 1 above.
  Keep your other Julia installations and package cache. If the old Julia still
  starts, check `command -v julia`, or set `JFEM_JULIA` to the matching executable
  path without flags. Remove an obsolete `WINGFEGEN_JULIA` override for Boxer,
  or point it to that same executable.
- **Updating JFEM:** save your Studies, stop the app and update the complete
  repository, keeping your Studies/decks and Julia depot. Run `bash setup.sh`
  at the updated repository root, then restart the app and reload the browser.
  Setup reuses cached packages and checks the shared image. A compatible image
  is reused; otherwise setup checks resources and attempts a fresh build.
  Low memory or an image-build failure selects normal Julia loading. First use
  after source/package updates may compile when using this fallback.
- **Julia not found:** put the tested Julia executable on PATH and reopen the
  terminal or launcher. `JFEM_JULIA` can name its full executable path without flags.
- **If a download stalls**, setup retries automatically. If
  setup still fails, follow the [package download instructions](../README.md#package-downloads).
  Rerun setup with the same account and wait for exit code 0 before launching.
- **Image missing or stale:** the app runs through normal Julia loading. No
  rebuild is needed to use it. Launchers check compatibility before loading
  an existing image. Do not force an old image with `-J`.
- **Image build skipped or failed:** setup reports the reason and continues
  without the image. This is a usable installation; launch the app normally.
  If package installation or verification fails, fix that separate error before
  launching. Do not force a stale image with `-J`.
- **Browser cannot connect:** wait for the console's ready message, then open
  its printed local address. Keep that console open while using the app.

`bash setup.sh --dry-run` shows the setup plan. Ordinary package
precompilation defaults to one task; this does not limit analysis threads. Do not delete your studies or decks
to repair an installation. See the [solver reference](../../utils/julia_tools/README.md)
for batch commands and representative precompile workloads.

The generated image (`sysimage/OpenJFEM_sysimage.dll` on Windows, `.so` on
Linux or `.dylib` on macOS) is local installation output. It is not included
in GitHub: it depends on the operating system, Julia version, CPU and source
revision. Setup handles its reuse/build automatically; launchers check the
receipt and run without it when unavailable.

## Already prepared Linux packages

Use this path when the Linux machine is disconnected and already has a working
Julia runtime, a hydrated Linux depot and the prepared Project/Manifest that
matches its cached versions. Download the complete current repository on a
connected computer (Windows is fine for downloading/copying the source) and
copy it into the Linux repository directory. Keep the prepared package records
and depot in place. The earlier two-file source-runner update alone does not
include all image-building helpers.

Open a Bash terminal at the repository root and set your existing locations:

```bash
export JFEM_PACKAGE_ENV=/path/to/prepared/project
export JULIA_DEPOT_PATH=/path/to/depot
```

`JFEM_PACKAGE_ENV` contains `Project.toml` and `Manifest.toml`;
`JULIA_DEPOT_PATH` contains the cached package sources and native artifacts.
Do not copy the prepared project over the repository's own project metadata.
Use the matching Julia executable already installed on Linux. The normal app
shortcuts can run now without a sysimage, using these cached packages.

The remaining steps are optional image construction only. PackageCompiler
must be present in the prepared environment, and a compiler must be available:

```bash
command -v gcc || command -v clang
```

If your compiler has another executable name/path, set `JULIA_CC` to it.
If you want the optional accelerator and have enough memory, check inputs and
build the shared image:

```bash
julia --startup-file=no --threads=2 --project="$JFEM_PACKAGE_ENV" \
  utils/julia_tools/build_prepared_sysimage.jl --check-only

julia --startup-file=no --threads=2 --project="$JFEM_PACKAGE_ENV" \
  utils/julia_tools/build_prepared_sysimage.jl
```

This does not run the installer or fetch missing inputs. Missing package trees,
platform artifacts (including lazy artifacts) or a compiler produce an error
before compilation. `--check-only` performs the checks without compiling an
image. A separate build environment under `sysimage/builds/` preserves the
prepared dependency graph and adds the local solver/application packages;
both original Project/Manifest pairs remain intact. PackageCompiler still
performs its internal instantiate/precompile checks against the already
cached build environment and may create compiled caches.

The builder creates a candidate image, checks imports in a fresh Julia process,
and publishes `sysimage/OpenJFEM_sysimage.so` and its `.jfem.toml` receipt after
success. Keep `JFEM_PACKAGE_ENV` and `JULIA_DEPOT_PATH` set when launching the
normal app shortcuts. They load the image only while its source, environment,
preferences and runtime identity match. A missing or stale default image falls
back to source loading. Rebuild with the same command after source, package
metadata/preferences or Julia changes; this prepared workflow does not require
`bash setup.sh --offline`.

Use `--threads=1` on the Julia command if build memory is limited. Workload
options `--deck PATH` (repeatable), `--manifest PATH` and `--flags NAME=value,...`
and a custom `--sysimage=/absolute/path/image.so` are supported. See
[Existing prepared package environments](../../utils/julia_tools/README.md#existing-prepared-package-environments)
for details. The generated image is local Linux output, not part of GitHub.

## Automatic image build and fallback

Normal setup requires no image-build decision. It reuses a compatible image
first, checks available RAM before a new build, and keeps memory headroom while
building. Insufficient or unknown memory, or an image-build failure, selects
ordinary Julia loading and setup continues. The console explains which mode is
ready. This automatic check is a resource safeguard, not a guarantee of a fixed
peak-memory requirement.

When a new image is needed, setup selects full training from 16 GiB of
available memory, compact package loading from 10 GiB, and ordinary Julia
loading below that. See [shared image profiles and diagnostics](../../utils/julia_tools/README.md#shared-image-workloads)
for details. A compact build uses one thread. You can request that profile
with `--sysimage-profile=compact` or upgrade it later with `--sysimage-profile=full`.

All applications provide the same features without an image. Initial startup
and the first calculation may compile Julia code; later requests reuse the
running process and normal package caches.

To intentionally skip image construction, the explicit option is:

```bash
bash setup.sh --no-sysimage
```

`--sysimage` remains supported and `--sysimage-threads=1` limits build
concurrency. Neither removes the automatic memory checks or guarantees a low RAM
peak. Set `JFEM_NO_SYSIMAGE=1` in the launch environment to force ordinary
package loading even when an image exists.

## Offline use

1. On a connected computer with the same OS, architecture and Julia release,
   complete normal setup for this checkout.
2. Copy the complete repository and Julia depot to the offline computer.
   The default depot is `~/.julia`; copy the depot named by
   `JULIA_DEPOT_PATH` instead if you set that variable.
3. Install the matching Julia runtime and put it on PATH. Run
   `bash setup.sh --offline` on the target computer. This uses cached packages and native
   artifacts. Image reuse/build and low-memory fallback are automatic here too.
4. If a package or artifact is missing, repeat setup on the connected computer
   and refresh the copied depot. Keep the pinned Manifest unchanged.

Boxer, PANDEATOR and the results viewer use bundled Babylon.js and browser
libraries, with no CDN downloads or pre-existing browser cache needed. Setup
includes the WebGPU shader compilers. The renderer prefers WebGPU and falls
back to WebGL if needed, reporting the active backend and fallback reason. Setup
verifies their files and checksums, including with `--boxer-only`. Keep the
complete repository together. If setup reports a missing or changed browser
asset, extract a fresh complete copy of the same release; do not copy individual
library files from another release.

Opening local models, solving them and reading `.jfem` results work offline
after Julia setup. Downloading new UIUC airfoils requires internet; locally
imported airfoils and profiles embedded in saved Studies work offline.
Julia packages and images are platform-specific; a cache from another operating
system is not sufficient.

[Illustrated PDF](../jfem_2026_installation_guide.pdf) · [Choose another OS](../README.md)

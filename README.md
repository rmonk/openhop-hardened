# openhop-hardened

Rebuilds upstream [openhop_repeater](https://github.com/openhop-dev/openhop_repeater) release tags as a smaller,
patched multi-arch image (amd64 + arm64). Each architecture is gated on a Trivy scan and a smoke test, and the
result is published to `ghcr.io/rmonk/openhop-repeater`.

At 1.1.4: Trivy findings dropped from 4,931 (26 critical, 554 high) to 257 (all in Debian packages with no fix
released yet), and the image shrank from 725 MB to 242 MB.

## What gets changed

| | Upstream `dockerfile` | Hardened `overlay/Dockerfile` |
|---|---|---|
| Base | `python:3.12-slim-bookworm` (Debian 12) | `python:3.12-slim-trixie` (Debian 13) + `apt-get upgrade` |
| Build tools | `build-essential`, `python3-dev` (pulls Debian's Python 3.11), `swig`, `git`, `-dev` headers shipped in the image | only in a `wheel-build` stage; the final image gets prebuilt wheels |
| `yq` | v4.40.5 release binary (2023, old Go) | newest yq release at least 14 days old, built from source with current Go |
| `wget` | installed | dropped (nothing in the app or entrypoint uses it) |
| Python deps | resolved fresh at build time (lower bounds only) | capped below the next major (next minor for 0.x) of what upstream's published image for that version contains |

The following are identical to upstream, so existing volumes and runtime installs keep working: UID/GID 15888 and
the dialout/gpio/spi groups, directories, the copied source tree in `/opt/openhop_repeater`, the entrypoint (yq
config merge), and the `~/.local` pip layout.

## Behavior changes

- **No compiler in the image.** Plugin wheels and pure-Python packages still install at runtime (plugin manager,
  sensor `auto_install_packages`). Packages that would have to be compiled from source no longer install.
- **The in-app updater can't upgrade inside the container** (no git). Upstream's in-container upgrade was lost on
  every container recreation anyway. Updates come from this pipeline instead.

## Keeping in step with upstream

Our Dockerfile replaces upstream's, so `scripts/prepare.sh` compares upstream's `dockerfile` with
`overlay/upstream-dockerfile.reviewed` and **fails with the diff if they differ**. Port the change into
`overlay/Dockerfile`, copy the new file over the reviewed one, and push.

- `watch-upstream.yml`: runs daily. It opens a PR bumping `UPSTREAM_VERSION` on a new release and dispatches the build.
- `build.yml`: runs on push/PR, manually, and weekly (Mon 06:23 UTC). Native amd64 and arm64 jobs each run
  prepare, build, Trivy gate, smoke test, then push an arch tag. A final job merges them into multi-arch tags.

## Accepted findings

`.trivyignore.yaml` (each entry is scoped to a package URL and expires):
- setuptools 70.3.0 advisories, coming from pip's vendored `pkg_resources` (pip's SBOM). The vulnerable code
  (PackageIndex, sdist handling, Windows legacy wheel install) isn't part of what pip vendors.

## Smoke test

`scripts/smoke-test.sh` starts the image with no radio and checks:
- the web server answers and the plugin manager starts
- the yq config merge ran
- no compiled extension is missing a shared library, and 17 key imports work (rrdtool, spidev, openhop_core, …)
- a restart with the same volumes works

## Tags

- `latest-hardened`, `<version>-hardened`, `<version>-hardened-<YYYYMMDD>`: multi-arch
- `<version>-hardened-<YYYYMMDD>-amd64` / `-arm64`: single architecture

## Local build

```bash
DOCKER=podman scripts/prepare.sh
podman build -f build/src/Dockerfile.hardened $(sed 's/^/--build-arg /' build/build-args) \
  -t openhop:hardened build/src
DOCKER=podman scripts/smoke-test.sh openhop:hardened
```

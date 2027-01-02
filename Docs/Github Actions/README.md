# GitHub Actions CI/CD — Architecture & Operations Guide

How this project builds firmware, ships packages and delivers hotfixes through GitHub Actions.

Everything runs on GitHub-hosted Ubuntu runners. There is no self-hosted infrastructure and no
state anywhere except two places:

- **GitHub Releases** — immutable firmware images people download and flash.
- **The `gh-pages` branch** — a git branch served as a website at
  `https://akbar-npj.github.io/msm8916-openwrt`, which devices read with `apk`.

Everything else in this document is bookkeeping around those two.

---

## 1. The three pipelines

There are six workflow files, but only a handful of things you can actually *do*:

| Pipeline | Workflow | Builds | Publishes to | Roughly |
|---|---|---|---|---|
| **Firmware** | `build-and-release.yml` | every board's images + the whole feed | a **test** GitHub Release + `releases/<version>` | 30-45 min |
| **Promotion** | `promote-release.yml` | nothing — it moves what the test build published | `releases/<base>`, root `firmware.json`, `latest` | ~1 min |
| **Package** | `publish-package.yml` | one package | the shared `gh-pages` feed | 7-35 min |
| **Hotfix** | `publish-package.yml` (`hotfix_title`; pinned use `scope=revision`) | one package | shared/ exact feed + `hotfix.json` | 7-35 min |
| **Kernel module** | `publish-kmod.yml` | the kernel + selected `kmod-*` | the target feed | 20-40 min |

The four build pipelines have the same shape: **build the thing -> sign the package index -> push
it where devices look.** The differences are only *what* is built and *which directory* it lands in.
A firmware build lands in a **test** directory, and `promote-release.yml` is what moves it in front
of devices — see section 2.

### Where things land

```text
GitHub Releases
  v25.12.6-r4/
    <board>-squashfs-boot.img, -system.img, -sysupgrade.bin, -firmware.zip
    recovery-*.img, kmods-msm8916-<version>.tar.gz, sha256sums

gh-pages branch  (served as https://akbar-npj.github.io/msm8916-openwrt)
  firmware.json                                  <- update manifest, all boards
  public-key.pem                                 <- stable feed signing key
  releases/25.12.6/                              <- SHARED by every 25.12.6 device
    packages/aarch64_generic/{base,luci,packages,routing}/
    targets/msm89xx/msm8916/packages/            <- kernel + kmod-*
  releases/25.12.6-r4/                           <- ONLY devices running r4
    ...same layout...
    hotfix.json                                  <- fixes offered to r4 devices
```

### The two feed scopes

This is the part worth internalising:

```text
releases/25.12.6/       every device on the 25.12.6 base reads this
                        written by: full releases, and package builds (scope=base)

releases/25.12.6-r4/    only devices running exactly r4 read this
                        written by: hotfix builds (scope=revision)
```

A fix compiled against image X must never reach image Y, which is why hotfixes get their own
directory. A *package* is normally architecture-independent, so it can safely go to the shared
directory and reach every device on that base version.

### Which pipeline do I need?

- Changed the kernel, a driver, a board config, or the image contents -> **firmware build**.
- Fixed a shell script or a LuCI page -> **package build**.
- Fixed something that must only reach devices already on this exact image -> **hotfix build**.
- Added or changed a kernel module -> **kernel module build**.

---

## 2. Firmware build — `build-and-release.yml`

Triggered by pushing a tag (`v*`) or manually from the Actions page.

```yaml
jobs:
  setup:    # resolve tag / version / feed base + the board list
  build:    # one runner: shared rootfs + all board boot/sysupgrade artifacts
  publish:  # assemble artifacts, publish the feed, cut the release
```

### Inputs

| Input | Default | Notes |
|---|---|---|
| `release_tag` | derived from `version` | `v25.12.6-r4` |
| `boards` | empty = all boards (currently 14) | space-separated, for a targeted fix release |

### Concurrency

```yaml
concurrency:
  group: release-build
  cancel-in-progress: false
```

All `gh-pages` writers — firmware builds, promotions, package/hotfix publishes, and kernel-module
publishes — share this concurrency group. Every run rewrites or pushes the shared feed, so
overlapping runs could clobber each other. `cancel-in-progress` is **false** so a queued run waits
rather than being killed by a later dispatch.

> **Dispatch one feed-writing run at a time.** GitHub keeps only **one pending run** per
> concurrency group, so a third dispatch silently cancels the queued one. It never shows up as a
> failure. Check `gh run list` before dispatching again.

### Job `setup`

1. Reads `version` (`25.12.6-r4`) and derives `base` by stripping the `-rN` suffix. Devices read
   `releases/<base>`, so that path must be published too.
2. Resolves the tag: input, else the pushed tag, else `v<version>`.
3. Resolves `boards` into a JSON list. Empty means every `diffconfigs/*` entry; an unknown board
   name fails immediately and lists the valid ones. The list filters staged per-board artifacts
   for a targeted release; the shared rootfs is always built from the full package union.

### Job `build` — shared rootfs + all board images

| Step | What it does |
|---|---|
| Checkout | `fetch-depth: 0` for tag metadata |
| Free disk | drops .NET/Android SDK and apt caches, freeing space quickly |
| Restore cache | tree/kernel/target/toolchain/hostpkg/dl/ccache — see section 8 |
| Prepare + key | `./build.sh prepare`, then writes `APK_SIGNING_KEY` to `openwrt/private-key.pem` |
| Build shared rootfs | `./build.sh build-all` — one multi-profile build with the shared package union; `BUILD_JOBS` overrides the default `nproc+1` in CI |
| Extra packages | feed-only packages only (CUPS/Ghostscript/km1590MF/SANE/AmneziaWG), reusing unchanged `.apk`s from the previous feed by source hash and re-signing the index |
| Save cache | `actions/cache/save` for missed exact caches, toolchain/dl, rolling ccache — main only; see section 8 |
| Stage + upload | `board-images` artifact (one `*-shared-squashfs-system.img` + per-board boot/sysupgrade/GPT/firmware), plus `feeds` and `package-sources.json` |

The signing key is written **after** `prepare`: a fresh prepare clones the OpenWrt tree and would
delete a `private-key.pem` placed there beforehand.

### Job `publish`

The only job that writes anything public.

| Step | What it does |
|---|---|
| Download artifacts | reassembles every board + the package feed |
| Frozen recovery images | re-attached unchanged from `RECOVERY_SOURCE_TAG` and checked against the frozen table in `msm89xx/recovery/README.md` (they embed git-ignored firmware) |
| Kmod bundle + checksums | `kmods-msm8916-<version>.tar.gz` and `sha256sums` |
| Merge checksums | splices into the published file — see below |
| `firmware.json` | merges into the published manifest, with `build_seq`/`build_label` for candidates |
| Feed -> gh-pages | writes only the isolated staging path `releases/<stage_version>` (`r6` for a normal release, `r6a` for a candidate) — never `releases/<base>` |
| GitHub Release | attaches every image and the checksum file, as a **prerelease** |

**Why the merges matter.** A targeted release (`boards=uf02 uz801`) stages only those boards'
per-board artifacts (the shared rootfs build still uses all profiles for the package union). The
manifest and the checksum file are shared by all boards, so both are downloaded, edited and
re-uploaded rather than regenerated — otherwise the other boards would silently disappear from the
release metadata.

**Why a test build leaves the shared feed alone.** `releases/<base>` is what every device reads,
and the feed directory is additive (`keep_files: true`), so a build that published there would add
another kernel generation — and pruning to the new vermagic would delete the kmods production
devices still need. A test build writes only `releases/<version>`, and the root `firmware.json`
keeps naming the previous release, so no unit is offered an upgrade.

### Promotion — `promote-release.yml`

The second half of a release: `workflow_dispatch` with `tag`, plus `dry_run`.
Run it **only when explicitly instructed to publish the validated TEST release
as production** — never automatically and never directly to production.

1. Verifies the tag exists, is a **prerelease**, is not a draft, and carries at least eight assets.
2. For a candidate (`v<version><letter>`, e.g. `v25.12.7-r6d`), verifies the manifest's logical
   `release` is `version` and its `build_seq` is positive, requires the target `v<version>` tag to
   be free, rewrites sysupgrade URLs from the candidate tag to the final tag, and preserves
   `build_seq`/`build_label`.
3. Copies the tested staging feed into `releases/<base>` and the exact-version/hotfix feed
   `releases/<version>`, and prunes every `kernel-*.apk` / `kmod-*.apk` the new build did not
   produce — `apk list -a` prints in index order, not version order, so a leftover generation makes
   a device believe its own kernel is missing.
4. Publishes that manifest as the root `firmware.json`, the file devices ask for first. This is
   when the release becomes visible.
5. Moves the release tag to the final `v<version>` (candidate label disappears), flips it to
   `--latest` and sets the production title.

It rebuilds nothing; it only retags/rewrites what the test build already published. The image's
`DISTRIB_RELEASE` stays the final version throughout candidate builds; `build_seq` orders equal
versions (r6a < r6b < … < promoted r6, and r6d already has the promoted sequence so it is up to
date). Promote **only after the image has booted on hardware** — that is the point of the split.

### Release artifacts

| File | Use |
|---|---|
| `*-squashfs-boot.img` | per-board extlinux bootfs (kernel + all DTBs + board-id) — fastboot / EDL |
| `*-shared-squashfs-system.img` | one shared read-only SquashFS rootfs (all board packages) — EDL |
| `*-squashfs-sysupgrade.bin` | per-board sysupgrade archive (bootfs + shared rootfs) — LuCI or CLI |
| `*-firmware.zip` | bootloader bundle (`aboot`/`hyp`/`tz`) + partition script — EDL |
| `kmods-msm8916-<version>.tar.gz` | offline copy of the target feed |
| `recovery-<board>.img` | frozen rescue image, boards with a recovery partition |
| `sha256sums` | checksums for all of the above |

---

## 3. Package build — `publish-package.yml`

One package, no images, no reboot. This is how a fix reaches devices without a reflash.

```sh
gh workflow run publish-package.yml --ref main -f package=msm89xx-scripts
# on the device:  apk update && apk upgrade msm89xx-scripts
```

### Inputs

| Input | Default | Notes |
|---|---|---|
| `package` | — | directory name under `packages/` |
| `base` | from `version` | feed base, i.e. `25.12.6` |
| `bump` | `true` | increments `PKG_RELEASE`; without it devices see the same version and do nothing |
| `board` | `hmuf02v5` | only matters for `kmod-*`, which are vermagic-locked |
| `target_package` | `false` | for packages built into the target (e.g. `base-files`) |
| `pkg_release` | — | explicit release for a target package |
| `skip_kernel` | `false` | skip the kernel tree for packages with no kernel modules |
| `scope` | `all` | `all` = shared `releases/<base>` + exact-version feed; `revision` = exact-version only (required for world-pinned target packages) |
| `delete` | — | `.apk` files to remove from the feed |
| `hotfix_title` | — | non-empty turns this into a hotfix — see section 4 |
| `hotfix_restart` | — | init scripts to restart after install |

### What it does

| Step | What it does |
|---|---|
| Resolve | validates the package and the feed base |
| Bump | `PKG_RELEASE` += 1 (unless `bump=false`) |
| Prepare | Docker image + OpenWrt tree |
| **Fetch the published feed** | restores `releases/<base>` (or `releases/<version>` for `scope=revision`) from `gh-pages` into `openwrt/bin/` |
| Build | just that package |
| Re-index + re-sign | regenerates `packages.adb` and signs it with `APK_SIGNING_KEY` |
| Verify | refuses to publish if the package count dropped |
| Publish | copies into `gh-pages` and pushes |

### Why the feed is restored first

`make package/index` indexes **whatever is in the build tree**. On a fresh tree that is exactly one
package, so the index it produces would describe one package and every other package would vanish
from `apk search` / `apk add` on every device. The job therefore downloads the currently published
feed first, adds the rebuilt package to it, and re-indexes the whole thing. The "verify nothing fell
out" step is the guard that this actually happened.

### Why it re-signs

`apk` verifies every `packages.adb` against a public key in `/etc/apk/keys/`. OpenWrt generates a
**random key per build** unless `openwrt/private-key.pem` already exists, so a job that skips the key
produces a feed every device rejects with `UNTRUSTED signature`. Both CI workflows write the
`APK_SIGNING_KEY` secret to that path and fail hard if it is unset.

---

## 4. Hotfix build — `publish-package.yml` with `hotfix_title`

A hotfix is not a separate workflow. Ordinary packages use the default `scope=all`
so the package lands in the shared feed and `hotfix.json` lands in the exact-version
directory; world-pinned target packages (for example `base-files`) use
`target_package=true`, `pkg_release=<n>` and `scope=revision`:

```sh
gh workflow run publish-package.yml --ref main \
  -f package=msm89xx-firmware-upgrade -f bump=false \
  -f skip_kernel=true -f scope=all \
  -f hotfix_title="what this fixes"
```

| | Package build | Hotfix build |
|---|---|---|
| Lands in | `releases/25.12.6/` (shared) + exact feed | exact feed + `hotfix.json`; ordinary hotfix also updates shared feed |
| Also writes | — | `hotfix.json` |
| Offered by | `apk upgrade` | `firmware-upgrade hotfix check` |

### The manifest

```json
{
  "build": "25.12.6-r4",
  "build_seq": 0,
  "hotfixes": [
    { "id": "2026-11-02-msm89xx-firmware-upgrade",
      "package": "msm89xx-firmware-upgrade",
      "version": "1.0-r13",
      "title": "...",
      "restart": [],
      "published": "2026-11-02" }
  ]
}
```

The URL is the applies-to tag, so a fix published here can never reach a different image. Publishing
the same `id` again replaces the entry rather than duplicating it. The workflow also refuses to
publish unless `version` matches the root production manifest's `release`; candidate fixes go into
the next candidate build, not the production hotfix channel. Target-package hotfixes must supply a
`pkg_release` above the `published-versions.json` high-water mark, and a hotfix invalidates the
affected feed-reuse unit in `package-sources.json` so the next release rebuilds it from source.

### Device side

`firmware-upgrade hotfix check` fetches `releases/<installed version>/hotfix.json`, compares each
entry against what is installed, and reports the ones that are newer. `hotfix apply` installs them
from the same revision directory. `build_seq` gates hotfixes to the promoted build sequence: an
older candidate that reports the same `DISTRIB_RELEASE` (e.g. r6b next to promoted r6d/r6) is told
to upgrade firmware first rather than applying packages built for the final image.

Two traps worth knowing:

- **A wrong clock breaks it silently.** `wget` rejects the TLS certificate, the fetch fails, and the
  command returns 1. It now logs the URL and the `wget` error and names the clock when the error
  looks like TLS, but check `date -u` first if a check fails for no obvious reason.
- **The channel cannot fix its own installer.** If the bug is in `firmware-upgrade` itself, the
  broken copy is the one running `hotfix apply`. A device needs one manual install or a new image.

### What a hotfix cannot do

- It cannot change the kernel. A `kmod-*` built for one kernel only loads on that kernel.
- It cannot be scoped per board. The manifest is keyed by build version, not by device.

---

## 5. Kernel modules — `publish-kmod.yml`

Kernel modules are the awkward case: a module only loads into the exact kernel it was compiled
against. That identity is the **vermagic**, and it is part of the kernel package version:

```text
kernel-6.12.112~8efa871abf779b5591d7c27483980dfd-r1
              ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ vermagic
```

Every `kmod-*` declares `kernel (=<version>~<vermagic>-r<N>)` as a dependency, so a module from a
different build is not "probably fine" — `apk` refuses it outright.

The vermagic is an md5 of the kernel config's `=y`/`=m` lines, so it changes whenever anything in
the kernel config changes.

### The workflow

```sh
gh workflow run publish-kmod.yml --ref main \
  -f kmods="kmod-ifb kmod-sched" -f checkout_ref=v25.12.6-r4 -f dry_run=true
```

| Step | What it does |
|---|---|
| Validate | resolves the feed base and the requested module list |
| Prepare | Docker image + OpenWrt tree at `checkout_ref` |
| Optionally bump | `LINUX_RELEASE`, so devices see a newer version |
| Fetch the published targets feed | so the index is complete afterwards |
| **Build the kernel** | populates `Module.symvers` and the configured tree |
| Build the modules | only the requested `kmod-*` |
| Verify | every requested module was actually produced |
| Re-index + re-sign | regenerates and signs `packages.adb` |
| Publish | pushes to `gh-pages` |

`checkout_ref` must be the release that produced the published kernel. Building from a different
tree gives a different vermagic and modules nobody can install. `dry_run=true` builds and verifies
but stops before pushing — use it the first time.

Publishing re-indexes and re-signs each destination directory (`releases/<base>` and
`releases/<version>`) from the `.apk` files actually present there. This keeps exact-only packages
(such as a `base-files` hotfix that promotion deliberately removed from the shared feed) in the
exact-version target index, and also refreshes `Packages.manifest`.

### The curated build-only set

Because `msm89xx` is not an upstream OpenWrt target, there is no upstream kmod feed to fall back on:
whatever this project does not compile simply cannot be installed.

By default OpenWrt only builds the kmods selected in the image plus their dependencies, which left
the feed incomplete — `apk add kmod-usb-net-rtl8152` failed even though the README suggested it.
Every `diffconfigs/<board>` therefore appends a curated block:

```text
CONFIG_PACKAGE_kmod-usb-net-rtl8152=m
```

`=m` is the point: the module is **compiled and published into the feed**, but **not installed into
the image**. Users install it on demand with `apk add <name>`.

> `CONFIG_ALL_KMODS=y` would build everything, but each kmod package `select`s its kernel
> dependencies, so it also forces ~227 extra **built-in** subsystems (cgroups/MEMCG, media/DVB/V4L2,
> DRM + fbcon, MPTCP, NFSD, ...) into a kernel that is deliberately tuned for this device. The
> curated set pulls in only modest USB/network/storage subsystems.

To extend the feed, add `CONFIG_PACKAGE_kmod-<name>=m` to `diffconfigs/<board>`. To confirm a
module is published, look for `kmod-<name>-*.apk` under `packages/`.

---

## 6. Auxiliary workflows

| Workflow | Trigger | Purpose |
|---|---|---|
| `build.yml` | manual | build one board (or all) and upload the images as artifacts. Publishes nothing — for "does it still compile?" |
| `tests.yml` | push, pull request, manual | runs `tests/*/run.sh` (currently `himi-ok-guard`). Touches nothing else |

`tests.yml` is keyed on the branch name rather than the ref, so a push to a branch with an open pull
request runs the suite once instead of twice.

---

## 7. The feed on `gh-pages`

### URLs devices actually use

```text
https://akbar-npj.github.io/msm8916-openwrt/releases/25.12.6/targets/msm89xx/msm8916/packages/packages.adb
https://akbar-npj.github.io/msm8916-openwrt/releases/25.12.6/packages/aarch64_generic/base/packages.adb
https://akbar-npj.github.io/msm8916-openwrt/releases/25.12.6/packages/aarch64_generic/packages/packages.adb
https://akbar-npj.github.io/msm8916-openwrt/releases/25.12.6/packages/aarch64_generic/luci/packages.adb
https://akbar-npj.github.io/msm8916-openwrt/releases/25.12.6/packages/aarch64_generic/routing/packages.adb
```

Written at first boot by `msm89xx/base-files/etc/uci-defaults/99-msm89xx-firstboot`. The upstream
OpenWrt feeds are added alongside them for the package sets this project does not build (notably
`telephony`).

There is no `CONFIG_VERSION_REPO` in this tree — the URLs are written literally by that firstboot
script.

### The signing key

OpenWrt signs every `packages.adb`. A device rejects a feed whose key it does not have, with
`UNTRUSTED signature`.

- **Secret:** `APK_SIGNING_KEY` holds the EC P-256 private key (PEM).
- **CI:** written to `openwrt/private-key.pem`; the job fails if the secret is unset.
- **Image:** the matching public key is embedded at `/etc/apk/keys/akbar-npj-v25.12.6.pem` and
  re-created by `99-msm89xx-firstboot`.
- **Published:** copied to every release dir and to the stable path
  `https://akbar-npj.github.io/msm8916-openwrt/public-key.pem`.

`apk-key-refresh` fetches that stable URL at boot and installs it when it differs from the on-disk
key, so a device carrying a stale key recovers without a reflash. It also warns when the feed no
longer offers the device's own kernel — the condition that actually breaks kmod installs.

> **Rotating the key:** generate a new EC P-256 pair, update the secret, replace the tracked public
> key in `msm89xx/base-files/etc/apk/keys/` **and** the heredoc in `99-msm89xx-firstboot`, then cut
> a release.

### Pruning

After each release the job re-clones `gh-pages` and deletes every `kernel-*.apk` / `kmod-*.apk`
that the current build did not produce. Other packages are untouched, because a hotfixed
`base-files` must survive a later release. All `gh-pages`-writing workflows share the
`release-build` concurrency group, and promotion/hotfix/kmod pushes retry with a rebase.

### The base-files version floor

Every image writes a line into `/etc/apk/world`:

```text
base-files=1719
```

That is a lock, and it is how a new image supersedes a hotfix: `apk upgrade` will not move a
locked package, so the image's own number is what wins after a flash.

**apk compares numbers, not contents.** Two consequences:

1. Re-publishing the same number with different bytes is a **silent no-op**. A device that already
   has `1720` sees "already installed", prints OK, and the fix never arrives. Nothing errors
   anywhere.
2. An image that ships a *lower* number than the hotfix channel can never supersede that hotfix.

Upstream derives the number from `COMMITCOUNT` — commits touching `package/base-files` — which
does not move between our releases. Every image we built shipped `1719` while the hotfix channel
had already served `1720`.

**The floor.** `openwrt-patches/812-base-files-release-floor.patch` replaces that line with

```make
BASE_FILES_RELEASE_FLOOR:=1721
PKG_RELEASE:=$(shell echo $$(( ... )))
```

so the package is `max(COMMITCOUNT, floor)`. Upstream's count takes over again once it passes the
floor, so this does not fork us from upstream permanently.

**The high-water mark.** `publish-package.yml` writes
`releases/<base>/published-versions.json` on every publish:

```json
{ "updated": "2026-11-03", "packages": { "base-files": "1720~981c978eff" } }
```

It is rebuilt from scratch each run — every `hotfix.json` already on `gh-pages`, then the existing
file, then this build — highest version wins. So it self-seeds on the first run and can never move
backwards.

**The guard.** The `setup` job of `build-and-release.yml` reads that file and **fails the release**
if the tree's floor is not strictly higher than the published `base-files`. Ten seconds, before
any runner starts, instead of an image nobody can hotfix.

> When it fires, bump `BASE_FILES_RELEASE_FLOOR` in
> `openwrt-patches/812-base-files-release-floor.patch` to one above the published version and
> commit that with the release. That is the whole procedure — the number is meant to be bumped by
> hand, at a release, deliberately.

### DRY_RUN

Both workflows take `dry_run`:

- **`publish-package.yml`** — everything runs for real (build, splice, index, manifests, the
  high-water mark) and the step prints the staged diff, then stops before the commit and push.
  Nothing leaves the runner, so it is safe against a live feed.
- **`build-and-release.yml`** — the floor check still runs and reports, but as a `::warning::`
  instead of failing the release.

```sh
gh workflow run publish-package.yml --ref main \
  -f package=base-files -f target_package=true -f pkg_release=1722 \
  -f scope=revision -f hotfix_title="..." -f dry_run=true
```

---

## 8. Caching

CI uses separate caches enabled only when `devenv/.env` pins a release tag
(`OPENWRT_VERSION=v<number>`); an unpinned ref such as `main` disables cache
restore/save because its upstream commit is not fixed and an old toolchain must
not be reused. The OpenWrt tree base in cache keys comes from `devenv/.env`
(`scripts/openwrt-version.sh --current`), not the project release `version` or
a feed override.

`scripts/ci-cache-hash.sh` computes six hashes from tracked inputs:

- **`compiler`** — compiler/build-flag identity: the script itself,
  `scripts/normalize-openwrt-mtimes.py`, `scripts/openwrt-{prepare,version}.sh`,
  `devenv/{Dockerfile,dependencies.sh,docker-compose.yml,.env}`, `build.sh`,
  `msm89xx/msm8916/target.mk`, `openwrt-overlay/tools/`, and the
  toolchain-relevant lines of `msm89xx/Makefile` and `diffconfigs/` (GCC,
  toolchain/CPU/optimization, USE/MUSL/LIBC, Go bootstrap). Board package and
  device selections are excluded so they do not wipe ccache.
- **`toolchain`** — `compiler` inputs plus `openwrt-patches/`, the full
  `openwrt-overlay/` and all `diffconfigs/`.
- **`buildstate`** — hostpkg inputs: `compiler` inputs plus `openwrt-patches/`,
  `openwrt-overlay/` and `packages/`.
- **`prepare`** — prepared source-tree inputs: `compiler` plus
  `openwrt-patches/` and `openwrt-overlay/`. Package and board changes do not
  force a fresh OpenWrt clone/feed checkout.
- **`kernel`** — kernel build inputs: `toolchain` plus `msm89xx/` and
  `scripts/board-profiles.py`. Any kernel config or patch change misses the
  kernel cache cleanly instead of reusing stale objects.
- **`target`** — target build/staging inputs: `compiler` inputs plus
  `openwrt-patches/`, `openwrt-overlay/`, `diffconfigs/`, `msm89xx/` and
  `scripts/board-profiles.py`. Repository `packages/` is excluded: their
  source mtimes are content-derived in CI, so OpenWrt's stamps rebuild changed
  packages inside the restored `build_dir` while unchanged package build
  directories remain reusable.

1. **`openwrt-tree-v3-<owrt>-<prepare>`** — exact key, no `restore-keys`.
   Prepared OpenWrt source tree (clone + pinned feeds + patches/overlay), with
   `dl/`, `staging_dir/`, `build_dir/`, `bin/`, `tmp/`, `.config*` and signing
   keys excluded (restored by their own caches/injected fresh).
2. **`openwrt-kernel-v3-<owrt>-<kernel>`** — exact key. The kernel source/build
   subtree `linux-msm89xx_msm8916/linux-*` plus kernel image outputs; package
   subdirectories inside the kernel dir are left to the target cache.
3. **`openwrt-target-v3-<owrt>-<target>`** — exact key. Target package
   `build_dir` and `staging_dir/target-*` state, excluding the kernel subtree
   (cached separately), `linux-firmware-*` and rootfs copies. Changed package
   sources are rebuilt by OpenWrt's normalized-mtime stamps.
4. **`openwrt-toolchain-v2-<owrt>-<toolchain>`** — exact key. Paths:
   `openwrt/staging_dir/{host,toolchain-*}`, `openwrt/build_dir/{host,toolchain-*}`.
5. **`openwrt-hostpkg-v2-<owrt>-<buildstate>`** — exact key.
   `openwrt/staging_dir/hostpkg`, `openwrt/build_dir/hostpkg`.
6. **`openwrt-dl-v2-<owrt>-<device|shared>-<run_id>-<attempt>`** — `openwrt/dl`
   upstream tarballs. Restore keys: same board/shared entry, then same OpenWrt
   base, then any `openwrt-dl-v2-`. Workflows fingerprint `openwrt/dl` before
   and after the build and save a new entry on `main` when it changed.
7. **`ccache-v3-<owrt>-<compiler>-<device|shared>-<run_id>-<attempt>`** —
   `.ccache` (`CCACHE_MAXSIZE=3G`, `CCACHE_COMPRESS=true` by default). Restore
   keys: same board/shared entry first, then any board/shared entry for the
   same compiler. Matrix workflows use `matrix.device`; release and publish
   workflows use `shared`. `build.sh` sets `CONFIG_CCACHE_DIR=/repo/.ccache`.

`build.sh clone_openwrt()` moves `dl/`, `staging_dir/` and `build_dir/` into
the fresh clone. In CI only (`CI=true`), `normalize_source_mtimes()` then gives
OpenWrt sources deterministic **content-derived** mtimes
(`scripts/normalize-openwrt-mtimes.py`): unchanged files keep the same mtimes
across checkouts, so OpenWrt's mtime-hashed stamp names (`find_md5`) match the
restored caches instead of rebuilding everything, while an edited file gets a
new stamp name. Local builds are never renormalised, so normal mtime change
detection is preserved. Correct cache reuse relies on the exact keys above:
any change to a cached component's inputs changes its key and misses cleanly.

### Feed `.apk` reuse

After the shared rootfs build, `scripts/ci-extra-packages.py` only compiles the
feed-only packages (`cups`, `ghostscript`, `km1590mf`, `sane-backends`,
`kmod-amneziawg`, `amneziawg-tools`, `luci-proto-amneziawg`). Packages already
built by the shared rootfs (LCD/battery apps, board kmods,
`package/kernel/linux`) are not compiled again. Each unit is hashed from the
toolchain/kernel hashes, its own source tree and its dependency units; when the
previous feed's `package-sources.json` has the same hash, its `.apk` files are
copied back (SHA-256 verified) instead of rebuilt, then `make package/index`
re-signs every feed index. The manifest is published next to each feed and at
`ci/latest-package-sources.json`, and promotion carries it into the production
feed. A missing/changed manifest simply falls back to a clean compile.
`publish-package.yml` and `publish-kmod.yml` invalidate any manifest unit for
the package they publish, so the next release recompiles that unit instead of
reusing the pre-hotfix `.apk`.

Toolchain, hostpkg, tree, kernel and target caches are saved only on
`refs/heads/main`, only after a successful build (and, for publish workflows,
only after the rebuilt feed passes verification), and in matrix workflows only
from the first board to avoid concurrent writers. The tree/kernel/target caches
are saved only by clean build/release workflows, not by `publish-package` or
`publish-kmod`, because those edit the tree for the run only (PKG_RELEASE /
LINUX_RELEASE bumps and the target-package stamp). `dl` and `ccache` use rolling
keys and are saved on `main` when their change checks pass. Failed/cancelled
builds never write partial caches, and tag builds do not save tag-scoped
caches: a tag release restores `main`'s caches, but only a run on `main` (e.g.
`gh workflow run build-and-release.yml --ref main`) refreshes them.

The `ccache -s` stats step runs inside the container with `CCACHE_DIR=/repo/.ccache`
and prefers `openwrt/staging_dir/host/bin/ccache` (the binary target packages
use). Host tools may compile through the apt ccache instead, so the printed hit
rate is an approximation for the whole build. Feature branches/PRs restore
`main`'s caches without creating branch-scoped copies. `ccache -s` is reported
on failures too (read-only).

The earlier v1 scheme (base-keyed combined cache + fixed `openwrt-toolchain-*` fallback) measured
116 min cold / 49 min warm on `jz02` (runs `53158984309`, `53173144131`), but it rebuilt host tools
on mtime-hash changes and lacked hostpkg/build-setting invalidation; v2 supersedes those caches.
v3 adds the prepared-tree and kernel/target build-dir caches, compressed 3G ccache, parallel
`BUILD_JOBS` configuration and source-hashed feed `.apk` reuse.

---

## 9. Operations

### Cut a release

```sh
# from main, with version already bumped in ./version
gh workflow run build-and-release.yml --ref main
sleep 15 && gh run list --workflow=build-and-release.yml --limit 1

# flash the test build on a bench unit, then:
gh workflow run promote-release.yml --ref main -f tag=v25.12.6-r7
```

### Replace a pre-release tag

```sh
git tag -f v25.12.6-rc1
git push origin v25.12.6-rc1 --force
```

The tag push triggers a full run; release assets with an existing name are replaced.

### Verify a release

```sh
curl -fsS https://akbar-npj.github.io/msm8916-openwrt/firmware.json | jq '.release, (.boards | keys)'
curl -fsS https://akbar-npj.github.io/msm8916-openwrt/releases/25.12.6-r4/hotfix.json | jq .
```

### Troubleshooting

| Symptom | Cause |
|---|---|
| `UNTRUSTED signature` on `apk update` | feed signed with a key the device lacks — check `APK_SIGNING_KEY` |
| `hotfix check` returns 1 with no output | fetch failed; usually a wrong clock (`date -u`) |
| `unable to select packages` on `hotfix apply` | the package is in a feed that was not passed as `--repository` |
| `apk search` shows almost nothing | an index was regenerated from a tree that was not restored first |
| kmods refuse to install | the feed's kernel vermagic differs from the device's kernel |
| a queued release vanished | a third dispatch replaced it — see section 2 |
| a new release never reaches devices | by design — promote it with `promote-release.yml` (section 2) |
| `is already a production release` | it was promoted already; re-cutting needs a new version |
| `base-files floor is N but … is already published` | the hotfix channel moved past the image line — bump `BASE_FILES_RELEASE_FLOOR` (section 7) |
| `Cannot read …/published-versions.json` | the high-water mark does not exist yet — publish any package once, or check gh-pages |
| a PR is `BLOCKED` with an empty `statusCheckRollup`, and `gh pr checks` says *no checks reported* | GitHub has not created the `pull_request` check suite yet. `push` runs are unaffected, so it is not the runner queue — dispatch it: `gh workflow run tests.yml --ref <branch>` |

---

## 10. Files

| Path | What |
|---|---|
| `.github/workflows/build-and-release.yml` | firmware pipeline (publishes a test release) |
| `.github/workflows/promote-release.yml` | moves a tested release to production |
| `.github/workflows/publish-package.yml` | package + hotfix pipeline |
| `.github/workflows/publish-kmod.yml` | kernel module pipeline |
| `.github/workflows/build.yml` | manual throwaway build |
| `.github/workflows/tests.yml` | shell test suite |
| `diffconfigs/<board>` | per-board OpenWrt config, incl. the curated kmod list |
| `msm89xx/base-files/etc/uci-defaults/99-msm89xx-firstboot` | writes the feed URLs and the key |
| `msm89xx/base-files/usr/sbin/apk-key-refresh` | key self-heal + kernel check |
| `packages/msm89xx-firmware-upgrade/` | `firmware-upgrade`, incl. `hotfix check/apply` |
| `openwrt-patches/812-base-files-release-floor.patch` | the `base-files` version floor |
| `gh-pages: releases/<base>/published-versions.json` | highest version ever published per package |
| `scripts/gen-firmware-manifest.py` | builds `firmware.json` |
| `build.sh` | local build driver used by CI |

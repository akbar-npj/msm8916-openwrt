# Releasing a Firmware Build

The runbook for cutting a release. It covers the branch model, the three files
that carry a version, what CI does, and how to verify — or replace — a release
that went out wrong.

For building and flashing an image by hand, see the
[Build & Flashing Reference](https://github.com/akbar-npj/msm8916-openwrt/wiki/Build-and-Flashing-Reference).

---

## TL;DR

```sh
# 1. bump the release (see §2) -- the version file is the only version to edit
printf '25.12.6-r4\n' > version

# 2. describe it (see §4)
$EDITOR RELEASE_NOTES.md

# 3. check it locally (see §5)
./build.sh guard
./build.sh build mifib-v12

# 4. promote through a PR -- direct push to main is rejected (see §6)
git checkout -b release/25.12.6-r8 origin/main && git add -A
git commit -m "release: 25.12.6-r8" && git push -u origin release/25.12.6-r8
gh pr create --base main --head release/25.12.6-r8 --title 'release: 25.12.6-r8' --body-file /tmp/pr.md
gh pr merge --merge

# 5. build a TEST release (see §7) -- a prerelease; no device is offered it
gh workflow run build-and-release.yml --ref main
gh run list --workflow=build-and-release.yml --limit 1

# 6. flash it on a bench unit; promote ONLY when explicitly told to publish
#    it as the production release (see §7.2)
gh workflow run promote-release.yml --ref main -f tag=v25.12.6-r4
```

> **Production promotion is explicit-only.** All release builds are TEST
> prereleases. Do not run `promote-release.yml` until the user explicitly says
> to publish that tested release as production; never infer permission from a
> green build, passing CI, or successful hardware validation. Do not publish a
> production release directly.

---

## 1. Branch model

| Branch | Role |
|---|---|
| Private `test/*` branches | Experimental work pushed to the private remote only; never pushed to the public repo. |
| Topic / integration branches (`fix/*`, `feat/*`, `docs/*`, `release/*`) | Branches on the public repo for review. Every change reaches `main` through a PR. |
| `main` | Released. Branch-protected; CI releases from here. Direct pushes are rejected for everyone. |

`staging-main` is not on the release path; it is an optional integration branch
and is not kept in lockstep with `main`. Do not try to fast-forward one from the
other or push commits from the private branches directly to a public branch;
open a deliberate publication PR (see [PRIVATE_BRANCHES.md](PRIVATE_BRANCHES.md))
and let the required CI checks run.

```sh
git fetch origin main
git checkout -b release/<version> origin/main
# ... commits ...
gh pr create --base main --head release/<version> --title 'release: <version>'
gh pr merge --merge
```

## 2. The version

`version` (repo root) is the **single source of truth**. It holds the full release
string, base plus revision suffix:

```
25.12.6-r3
└──┬──┘ └┬┘
   │     └── release revision — bump this for every release, even a rebuild
   └──────── OpenWrt base version — only changes when the upstream tree changes
```

The value is **always a final numbered version**, never a candidate suffix such
as `r6a`.  Candidate builds of the same release keep this value unchanged; their
candidate label and monotonic build sequence are carried separately.

What reads it:

| Consumer | What it takes |
|---|---|
| `build-and-release.yml` → `TAG` | `v$(cat version)` for a normal release; `v<version><candidate_label>` for a dispatched candidate |
| `build-and-release.yml` → `BASE` | `${VERSION%-r*}` → the feed path `releases/<base>/` devices poll |
| `build-and-release.yml` → `STAGE_VERSION` | `releases/<stage_version>` staging feed: version for a normal release, version+label for a candidate |
| `gen-firmware-manifest.py` | `version` + `--build-seq` + `--build-label` → `firmware.json`, what the LuCI upgrade page compares against |
| `build.sh prepare_config` | stamps `CONFIG_VERSION_NUMBER` into `.config` → `/etc/openwrt_release` → `DISTRIB_RELEASE`; also writes `/etc/msm8916-build` with `BUILD_VERSION`, `BUILD_LABEL`, `BUILD_SEQ` |

### 2.1 Candidate releases (`r6a`, `r6b`, … → `r6`)

A candidate is a TEST build of the **same logical version**:

- `DISTRIB_RELEASE` is `25.12.7-r6` on r6a, r6b, … and on promoted r6;
- the candidate label lives only in the release tag (`v25.12.7-r6a`), the staging
  feed path (`releases/25.12.7-r6a`), the manifest `build_label` (`r6a`) and the
  separate image metadata `/etc/msm8916-build`;
- a positive `build_seq` (`1`, `2`, `3`, `4` …) is stamped into both the image
  metadata and `firmware.json`.

`firmware-upgrade` compares `DISTRIB_RELEASE` first and, only when versions are
equal, `build_seq`.  This gives the ordering

```
25.12.7-r5 < 25.12.7-r6a(seq1) < 25.12.7-r6b(seq2) < 25.12.7-r6d(seq4)
25.12.7-r6(seq4 promoted from r6d) == r6d → up to date
25.12.7-r7... > any r6 candidate/final
```

After r6d is promoted, `r6a/b/c` devices see the production manifest with the
same version but `build_seq=4` and are offered the upgrade to production r6;
r6d devices already have the promoted bits and are not offered an update loop.
No image rebuild is needed for promotion.

Candidate dispatches (from `main`, whose `version` is `25.12.7-r6`):

```sh
gh workflow run build-and-release.yml --ref main \
  -f candidate_label=a -f build_seq=1
# next candidate after a fix reaches main:
gh workflow run build-and-release.yml --ref main \
  -f candidate_label=b -f build_seq=2
```

Candidate feeds are isolated under `releases/25.12.7-r6a`, etc.; they never
write `releases/25.12.7` or the root `firmware.json`.  Candidate fixes go into
the next candidate image, not the hotfix channel.

That last row is the one that bites. `CONFIG_VERSION_NUMBER` used to be a
hand-maintained copy inside all `diffconfigs/` files, and r3 shipped with it
still reading `25.12.6-r2` — so every r3 image *reported* r2. `firmware-upgrade`
compares the device's `DISTRIB_RELEASE` against the manifest, so such a device
believes it is one release behind forever and re-offers the same update on every
check. `build.sh` now stamps the value from `version` on every build; the
diffconfigs still carry a copy for readability, but it is overwritten.

```sh
# after any build, this must equal the version file:
grep DISTRIB_RELEASE openwrt/build_dir/target-aarch64_generic_musl/root-msm89xx/etc/openwrt_release
```

**Do not use `./build.sh version` for this.** That command manages the upstream
OpenWrt *base* checkout (`devenv/.env`, which upstream commit the tree is pinned
to). The `-rN` suffix is only ever the `version` file.

## 3. Package releases

A package whose files changed gets a `PKG_RELEASE` bump in its `Makefile`, so
`apk` sees a new version and the feed actually replaces it:

```sh
grep -rn 'PKG_RELEASE' packages/*/Makefile
```

Image contents do not depend on this (the image is assembled from the tree), but
the **published package feed** does — an unchanged `PKG_RELEASE` means
`apk upgrade` will not pick the new file up. Bump it whenever a package's
`root/` tree changes.

### 3.1 Package hotfix without a release

A fix that lives only in a package (`base-files` scripts, a LuCI app, a feed
package) ships through the feed, not through a new image. `version` and
`RELEASE_NOTES.md` stay untouched: the device keeps reporting e.g.
`25.12.6-r4`.

**1. Publish it.** `.github/workflows/publish-package.yml` rebuilds the one
package against the released toolchain and splices it into the feed that is
already published, then re-signs the index.

```sh
# a package under packages/
gh workflow run publish-package.yml --ref main -f package=luci-app-foo -f bump=true \
  -f hotfix_title="one line for the firmware-upgrade page"

# a TARGET package (base-files): its PKG_RELEASE is $(COMMITCOUNT), which does
# not move between releases, so stamp an explicit number instead
gh workflow run publish-package.yml --ref main \
  -f package=base-files -f target_package=true -f pkg_release=1719 \
  -f hotfix_title="one line for the firmware-upgrade page"
```

`target_package` also re-indexes and re-signs `bin/targets/.../packages`,
where a target package lands. `bump` is skipped for it.

`hotfix_title` is **required** whenever `package` is set: it is what writes the
`hotfix.json` entry, and without it the feed is updated while the page and the
banner stay silent. The workflow refuses the run rather than publishing a fix
no device is offered. The full maintainer checklist, including the failure each
step prevents, is [`HOTFIX_CHECKLIST.md`](HOTFIX_CHECKLIST.md).

The workflow also refuses to publish when `version` does not match the root
production manifest's `release`: hotfixes only target the promoted production
build.  Candidate fixes go into the next candidate image (`r6b`, `r6c`, …);
do not publish them with `publish-package.yml`, because `scope=all` would write
into the shared `releases/<base>` feed.

`hotfix.json` records the promoted `build_seq`.  `firmware-upgrade hotfix
check/apply` ignores hotfixes whose `build_seq` is newer than the running
image, so an r6b/r6c candidate cannot install a package hotfix built for the
promoted r6d(r6) rootfs; it is told to upgrade firmware first.  Promotion keeps
the exact-version feed at `releases/<version>` (e.g. `releases/25.12.7-r6`),
which is where both ordinary hotfixes and world-pinned `base-files` hotfixes
are looked up.  The candidate/build metadata file `/etc/msm8916-build` is
installed from the image's rootfs overlay (`openwrt/files/etc`), not owned by
the `base-files` package, so a `base-files` hotfix cannot drop or rewrite it.

**2. Check what was published** - do not trust the run summary:

```sh
curl -s https://akbar-npj.github.io/msm8916-openwrt/releases/25.12.6/targets/msm89xx/msm8916/packages/index.json \
  | grep -o 'base-files[^"]*'
# base-files": "1719~981c978eff
```

and confirm the `.apk` really carries your file - the index says nothing about
contents:

```sh
A=openwrt/staging_dir/host/bin/apk
$A adbdump <feed>/base-files-1719~981c978eff.apk | grep -A3 'name: sim-hotplug'
# size + hash must equal the file in the tree (md5sum it if unsure)
```

**3. Install it on the device. `apk upgrade` is a no-op for base-files.**

The image build version-pins three packages in `/etc/apk/world`:

```
base-files=1718~981c978eff
kernel=6.12.112~8efa871abf779b5591d7c27483980dfd-r1
libc=1.2.5-r5
```

`apk` honours the pin, so `apk upgrade base-files` skips it **and still prints
`OK: 83.1 MiB in 307 packages`**. LuCI's upgrade button does the same. The
version in the command is what makes it an upgrade, and it moves the pin with
it:

```sh
apk update
apk add 'base-files=1719~981c978eff'
/etc/init.d/sim-hotplug restart      # the upgrade replaces files, not the daemon
```

Packages that are not pinned (`luci-app-*`, `msm89xx-scripts`, kmods) take the
normal form: `apk update && apk upgrade <package>`.

**4. Verify on the device.**

```sh
apk list -I | grep base-files              # 1719~981c978eff
grep -c restart_modem /usr/sbin/sim-hotplug  # the new code, not the image's
logread -e sim-hotplug | tail                # behaviour after the restart
```

**Rollback.** The previous build stays in the published feed and its index, so
the same command with the old version moves the pin back:

```sh
apk add 'base-files=1718~981c978eff'
```

Do not prune old `.apk` files from gh-pages - they are the rollback path.

## 4. `RELEASE_NOTES.md`

This file *is* the release body (`body_path: RELEASE_NOTES.md` in the workflow).
It holds the notes for **the current release only** — one `### v…` entry, no
older releases. (Historical notes live in the wiki and in git history.)

Entry shape — concise, bulleted, one release only:

```markdown
### v25.12.6-r4 (YYYY-MM-DD) — built from `main`

> 🆕 **First-release highlights** — one-line caveat if the upgrade path needs a manual step.

- 🎯 **Headline fix (fix)** — what changed and why it mattered, in user terms.
- 🔋 **Another fix** — symptom → cause → fix, kept to one or two lines.
- 🔐 **Security** — backported CVE-… if any.
- 🧰 **Also** — small fixes, as a final bullet or two.
```

Write for someone who owns the device, not for someone who reads the diff: lead
with the symptom they would have seen, then the cause, then the fix. Keep it
bulleted and scannable; add a `**⚠️ Known issues**` bullet if anything is still open.

## 5. Pre-flight

```sh
./build.sh guard                 # live openwrt/ tree matches msm89xx/ + packages/
./build.sh build-all             # shared rootfs + all board boot/sysupgrade images
# or, for a quick single-board check: ./build.sh build mifib-v12
```

`./build.sh build-all` is the release build: one multi-profile OpenWrt
invocation with the shared package union and one
`*-shared-squashfs-system.img`. It emits per-board boot/sysupgrade, GPT,
flasher and firmware artifacts from that same rootfs. Per-board system images
(`*-squashfs-system.img`) are not generated.

Then verify the artifact, not the source:

```sh
I=openwrt/bin/targets/msm89xx/msm8916/*mifib-v12-squashfs-sysupgrade.bin
mkdir -p /tmp/chk && tar -xf $I -C /tmp/chk
unsquashfs -d /tmp/chk/root /tmp/chk/sysupgrade-generic-mifib-v12/root
grep DISTRIB_RELEASE /tmp/chk/root/etc/openwrt_release      # must match version
# The shared system image must agree with the sysupgrade rootfs:
S=openwrt/bin/targets/msm89xx/msm8916/*-shared-squashfs-system.img
unsquashfs -d /tmp/chk/shared "$S" 2>/dev/null
diff -rq /tmp/chk/root /tmp/chk/shared | head            # shared image also has metadata
```

CI owns the full multi-board build — build all locally with `build-all` (or
**one** board for a quick check), and use `apk add` over the feed to check a
package rather than reflashing for it.

## 6. Promote

Both `main` and `staging-main` run with `enforce_admins: true`, so a direct
`git push` is **rejected for everyone, the lead included** — the release lands
the same way as any other change, through a PR that has to pass
`Shell test suites`. The old fast-forward dance is therefore gone; `main` is
updated by merging the PR.

```sh
git checkout -b release/25.12.6-r8 origin/main
printf '25.12.6-r8\n' > version        # §2
$EDITOR RELEASE_NOTES.md               # §4
./build.sh guard && ./build.sh build-all   # §5
git add -A && git commit -m "release: 25.12.6-r8"
git push -u origin release/25.12.6-r8

gh pr create --base main --head release/25.12.6-r8 --title 'release: 25.12.6-r8' --body-file /tmp/pr.md
gh pr merge --merge                    # after the check is green
```

`main` also requires the branch to be up to date (`strict: true`). If the PR goes
`BEHIND`, update it — `gh pr update-branch <n>` — which re-runs the check.

`staging-main` is no longer on the release path. It is an integration branch for
board work and is not kept in lockstep with `main`; do not try to fast-forward
one from the other. See `MAINTAINERS.md` § "Branch protection and review flow".

## 7. Build and publish

```sh
gh workflow run build-and-release.yml --ref main
sleep 15 && gh run list --workflow=build-and-release.yml --limit 1
```

Inputs (all optional):

| Input | Default | Notes |
|---|---|---|
| `release_tag` | derived from `version` | `v25.12.6-r3`; for a candidate must equal `v<version><candidate_label>` |
| `candidate_label` | empty | one lowercase letter `a`–`z`; makes a TEST candidate for the `version` in `./version` (e.g. `a` → `v25.12.7-r6a`) |
| `build_seq` | empty/0 | positive monotonic integer required with `candidate_label`; `1` for r6a, `2` for r6b, … |
| `boards` | empty = all boards | a space-separated list for a targeted fix release |

With `boards` set, only those boards' per-board artifacts are staged (the
shared rootfs contains the complete package union and is always rebuilt).
Two merges keep the rest of the release coherent: `firmware.json` keeps the
other boards' entries, and `sha256sums` is spliced so their checksum lines
survive instead of being replaced by a file that only covers the rebuilt
boards.

The pipeline is `setup` → `build` (one job running `./build.sh build-all`
for the shared rootfs and every board's boot/sysupgrade artifacts) →
`publish`. One build job avoids duplicating the same rootfs on a per-board
runner; the release ships one shared `*-shared-squashfs-system.img` instead of
dozens of per-board system images.

### A build publishes a TEST release

The job does not publish straight to production.  It writes the GitHub release as
a **prerelease**, deploys the feed only to its isolated staging path
`releases/<stage_version>` (`releases/25.12.7-r6` for a normal release,
`releases/25.12.7-r6a` for a candidate), and leaves the shared
`releases/<base>` feed and the root `firmware.json` alone.  Nothing a running
device polls can see it — `firmware.json` still names the previous release, so
no unit is offered an upgrade.

That isolation is deliberate.  `releases/<base>` is what every device reads, and
the kernel/kmod prune keeps only the vermagic this build produced, so publishing
a test build there would delete the kmods production devices still need.
Candidates are further isolated from each other and from the production
exact-version hotfix path: promoting an accepted candidate copies its feed to
both `releases/<base>` and `releases/<version>` (the hotfix path a device
reporting `DISTRIB_RELEASE=25.12.7-r6` polls).

Flash it, then promote it with §7.2.

> **Dispatch one feed-writing run at a time.** Releases, promotions, package
> hotfixes and kernel-module publishes all share the `release-build`
> `concurrency` group, so a second dispatch waits instead of running
> concurrently — that is what stops two runs from writing the shared
> `gh-pages` feed and `firmware.json` at once. GitHub only keeps **one pending
> run** per group, though: if a third dispatch arrives while the first is still
> running, the second queued run is **silently cancelled** and never shows up as
> a failure. Run `gh run list` before dispatching again; if a queued run
> vanished, just dispatch once more.

Watch it without polling in a loop:

```sh
gh run view <run-id> --json status,conclusion -q '.status + " " + (.conclusion // "-")'
gh api repos/akbar-npj/msm8916-openwrt/actions/runs/<run-id>/jobs \
  --jq '.jobs[].steps[] | "\(.number) \(.status) \(.name)"'
```

### 7.1 Attach the frozen recovery images

The job does **not** build `recovery-<board>.img`: the image embeds the WCNSS
firmware and the calibrated wlan NV, which are git-ignored
(`msm89xx/recovery/blobs/`), so CI has nothing to build it from.  The images
are **frozen** instead — a recovery only has to bring the stick back, and one
that has booted on hardware is better than a fresh build.

The maintainer published the six assets on the `recovery-freeze-pr295`
prerelease at
https://github.com/akbar-npj/msm8916-openwrt/releases/tag/recovery-freeze-pr295.
The workflow's *Attach the frozen recovery images* step copies them onto
**every** new release (`RECOVERY_SOURCE_TAG` at the top of that step). They are
listed in `sha256sums` too, so a release is complete with no manual upload at
all.

This refresh changes only `recovery-mf800b-lcd.img` with the PR #295 recovery
CGI and page fixes. The other five assets are byte-identical to `v25.12.6-r4`.
The LCD image passed a one-shot RAM boot; installed p17 boot and a real
recovery sysupgrade remain untested.

The workflow verifies the size and sha256 of all six frozen images against the
frozen table in `msm89xx/recovery/README.md` before checksums are computed, and
stops the release if an asset is missing, empty or mismatched.

The hashes and the verified-on dates live in `msm89xx/recovery/README.md`
§ "Shipped (frozen) images" — that table, not the asset, is the record.

**Only when you deliberately rebuild an image** (the rebuild triggers are
listed in that README) do you touch the source release: replace the asset
there, and every later release inherits the new one.

```sh
mkdir -p /tmp/rel
cp msm89xx/recovery/mifib-v12.img /tmp/rel/recovery-mifib-v12.img
cp msm89xx/recovery/hmuf02v5.img /tmp/rel/recovery-hmuf02v5.img
cp msm89xx/recovery/jz0145.img /tmp/rel/recovery-jz0145.img
cp msm89xx/recovery/mifid.img /tmp/rel/recovery-mifid.img
cp msm89xx/recovery/mf601stc-v02.img /tmp/rel/recovery-mf601stc-v02.img
cp msm89xx/recovery/mf800b-lcd.img /tmp/rel/recovery-mf800b-lcd.img
sha256sum /tmp/rel/*.img            # must match the frozen table
gh release upload recovery-freeze-pr295 /tmp/rel/recovery-*.img --clobber
```

Update the table in `msm89xx/recovery/README.md` (size, sha256, verified date)
in the same commit.  The frozen table is the record for the expected hash:
update it and the matching pin in `.github/workflows/build-and-release.yml`
in the same commit, so the two cannot drift apart. If `RECOVERY_SOURCE_TAG` is ever repointed, upload all
frozen images to the new tag first: the workflow fails the release if it cannot
download them.
### 7.2 Promote to production

> **Wait for explicit instruction.** Run this workflow only after the user says
> to publish the validated TEST release as production (for example, “publish
> it as a production release”). Never promote automatically or on the strength
> of a green CI run or a successful bench test alone.

```sh
# normal numbered test release -> production
gh workflow run promote-release.yml --ref main -f tag=v25.12.6-r4

# accepted candidate -> production r6, without rebuilding
gh workflow run promote-release.yml --ref main -f tag=v25.12.7-r6d
```

It rebuilds nothing: everything it needs was published by the test build.

For a normal tagged build (`v25.12.7-r5`) the tag equals `v$(cat version)`.
For a candidate (`v25.12.7-r6d`), the logical version comes from `version`
(`25.12.7-r6`); the candidate tag must be `v<version><one lowercase letter>`,
the staging feed is `releases/<candidate tag without v>` and the manifest must
carry a positive `build_seq` and matching `build_label` (`r6d`).  The target
production tag `v25.12.7-r6` must not already exist.

1. Refuses unless the tag exists, is a **prerelease** (unless `feed_only=true`
   on an already production tag), is not a draft, and carries at least eight
   assets — a partial or already-promoted release cannot slip through.
2. Rewrites the manifest's sysupgrade URLs from the candidate tag to the final
   tag (`v25.12.7-r6d` → `v25.12.7-r6`), preserving `build_seq`/`build_label`.
3. Copies the tested feed from `releases/<source_version>` into
   `releases/<base>` — target package feed, arch feed, per-release manifest and
   public key — and prunes every `kernel-*.apk` / `kmod-*.apk` this build did
   not produce.  It also populates `releases/<version>` (e.g.
   `releases/25.12.7-r6`) as the exact-version/hotfix feed.
4. Publishes the rewritten manifest as the root `firmware.json`, the file
   devices ask for first.  This is the moment the release becomes visible.
5. Renames the candidate release tag to `v25.12.7-r6` (creating the tag at the
   same source commit), flips it to `--latest` and sets the production title.
   The tested image bytes are unchanged.

`-f dry_run=true` does everything except the push, tag creation and release
edit, and prints the staged diff.  `feed_only=true` remains for maintenance on
an already-promoted numeric tag (it does not move the release or tag).

**Promote only after the image has booted on hardware.** That is the whole point
of the split: a bad build fails on a bench unit instead of on a user's stick.  r6
added `allow-set-time` to the PM8916 RTC and made every board stop booting; it
reached production only because a release used to publish straight there.

## 8. Verify the release

```sh
gh release view v25.12.6-r3 --json tagName,isDraft,assets
gh api repos/akbar-npj/msm8916-openwrt/contents/firmware.json?ref=gh-pages \
  --jq '.content' | base64 -d | head -40
```

Check 1–3 against the **test** release, before promoting. 4–6 only become true
after §7.2, because the feed and `firmware.json` do not move until then.

Check, in order:

1. **The tag is not a draft** and carries all boards (plus `kmods-*.tar.gz`),
   exactly one `*-shared-squashfs-system.img`, and no per-board
   `*-squashfs-system.img` duplicates.
2. **The manifest agrees with the asset.** `firmware.json` publishes a `sha256`
   per board; it must equal the hash of the uploaded file:
   ```sh
   gh release download v25.12.6-r3 --pattern '*mifib-v12-squashfs-sysupgrade.bin'
   sha256sum *mifib-v12*sysupgrade.bin
   ```
3. **The image reports the right version.** Download it, unpack the squashfs, and
   read `/etc/openwrt_release`. This is the check that would have caught the r3
   version bug before it shipped. For a candidate also read
   `/etc/msm8916-build`: `BUILD_LABEL` must match the candidate tag and
   `BUILD_SEQ` must match the manifest `build_seq` (and must equal, not replace,
   the numeric `DISTRIB_RELEASE`).
4. **The feed serves it**: `https://akbar-npj.github.io/msm8916-openwrt/firmware.json`.
5. **The recovery assets are attached** and match the frozen hashes in
   `msm89xx/recovery/README.md` (§7.1 uploads them by hand).
6. **The upgrade path works** — the one thing CI cannot test. Leave a device on
   the previous release, open the LuCI update page, and let it download and flash.
   Confirm the banner, then confirm `DISTRIB_RELEASE` afterwards; a device that
   still reports the old version will offer the same upgrade forever.

## 9. Re-cutting a bad release

Same version number, replaced:

```sh
gh release delete v25.12.6-r3 --yes --cleanup-tag
git push origin :refs/tags/v25.12.6-r3     # only if the tag survived
gh workflow run build-and-release.yml --ref main
```

The new run regenerates `firmware.json` from the freshly built binaries (the
merge only preserves boards this run did not build) and re-publishes the feed
with `keep_files: true`, so the same `releases/25.12.6/` path is overwritten in
place. Devices that already flashed the bad build will re-offer the update and
correct themselves.

If the bad release is already widely installed and the version string itself is
wrong (as in r3), prefer the **next** revision instead — deleting a tag that
devices have cached in a manifest leaves them pointing at a 404 until the new
manifest lands.

## 10. Gotchas

| Symptom | Cause | Fix |
|---|---|---|
| Release dies at "Prepare OpenWrt Tree", `git clone` exit 128 | `actions/cache` pre-created `openwrt/` | handled in `clone_openwrt` (temp clone + swap) |
| Every device reports the previous release | `CONFIG_VERSION_NUMBER` stale | automatic since the `build.sh` stamp — verify with §2 |
| Upgrade offered but `do_upgrade` refuses | device is below `min_version` (`25.12.6-r1`) | flash manually once; the floor only moves for a genuinely un-flashable jump |
| Feed 404 after a release | only `releases/<version>` published | the workflow publishes `releases/<base>` too — check both |
| `gh` says the tag exists | a previous run created it before failing | `--cleanup-tag` on delete, or bump the revision |
| Local build has old code | `./build.sh kernel` is compile-only and does not install into `root-msm89xx` | use `./build.sh build <board>` or `./build.sh build-all` |
| Old per-board `*-squashfs-system.img` files in `bin/` | earlier per-board build left them | `build-all` removes them and release staging skips non-shared system images |
| Build log has hundreds of `ERROR:` lines | postinst scripts echoing `ERROR: …` | look for `*** Error N` and a missing `==> Finished in` instead; use `grep -a` (the log contains escape sequences) |
| `apk upgrade base-files` prints `OK` but the version does not change | the image pins `base-files` in `/etc/apk/world` | `apk add 'base-files=<version>'` (§3.1) |
| `apk` fails with `kernel-... breaks: world[kernel=...]` | a duplicate `kernel=` line left in the world by an older image | delete the stale line, or `firstboot -y` |

## Checklist

- [ ] `version` bumped (`-rN` incremented; **not** an `r6a` candidate suffix)
- [ ] candidate builds: `candidate_label` matches the tag, `build_seq` is strictly greater than the last candidate, `DISTRIB_RELEASE` still equals `version`, and `/etc/msm8916-build` matches the manifest
- [ ] `RELEASE_NOTES.md` updated with **only this release's** notes (no older entries, no dangling cross-references)
- [ ] `PKG_RELEASE` bumped for every package whose files changed
- [ ] `./build.sh guard` in sync
- [ ] `./build.sh build-all` succeeds and emits one shared system image
- [ ] image `DISTRIB_RELEASE` matches `version` (check a shared-rootfs unpack too)
- [ ] flashed and smoke-tested on the bench
- [ ] release PR opened from a clean publication branch and merged to `main` (no direct push, no private-branch bypass)
- [ ] `./build.sh build-all` and CI visible; `main` up to date with the release commit
- [ ] CI run green, release not a draft, all boards + kmods attached
- [ ] `recovery-*.img` present on the release and matching the frozen table (§7.1)
- [ ] manifest `sha256` matches the uploaded asset
- [ ] upgrade tested from the previous release on a real device
- [ ] hotfix published only after production promotion, with `build_seq` matching the promoted manifest; candidate fixes were folded into the next candidate instead

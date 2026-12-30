#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Hardware-free tests for scripts/new-board.py, the board scaffolder.
#
# The tool reads a vendor DTB and writes a board DTS plus the five places that
# register a board.  It is the one thing that touches all of them at once, so a
# silent mistake there produces a board that builds and does not boot.  The
# suite runs it against the checked-in UFI003 vendor DTB in a throwaway tree:
# read-only by default, one full --write, and the refusals that keep it from
# clobbering an existing board.
#
# Needs dtc, for the .dts input path only: a .dtb is parsed in-process, which
# is also why one of the checks asserts that fdtget is never invoked.  Asking
# fdtget for one property at a time was 28 000 processes and 11 s per run.
# --self-check mutates the tool and requires a targeted check to go red for
# each mutant.

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TOOL_SRC="$ROOT/scripts/new-board.py"
DTB="$ROOT/Docs/Boards/UFI003_MB_V02/dtb02.dtb"
SELF_CHECK=0
[ "${1:-}" = "--self-check" ] && SELF_CHECK=1

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*"; }

if ! command -v dtc >/dev/null 2>&1; then
	printf 'new-board-tool: dtc missing (install device-tree-compiler)\n' >&2
	exit 2
fi
[ -f "$DTB" ] || {
	printf 'new-board-tool: missing fixture %s\n' "$DTB" >&2
	exit 2
}

TREE=$(mktemp -d /tmp/new-board-tool.XXXXXX)
trap 'rm -rf "$TREE"' EXIT

# scratch -- a throwaway tree holding what the tool reads, plus the tool itself:
# ROOT is derived from the script's own path, so the copy has to live inside the
# tree it is meant to work on.
scratch() {
	rm -rf "$T"
	mkdir -p "$T"
	cp -a "$ROOT/diffconfigs" "$ROOT/version" "$T/"
	cp "$ROOT/MAINTAINERS.md" "$ROOT/CODEOWNERS" "$ROOT/README.md" "$T/"
	mkdir -p "$T/msm89xx" "$T/.github" "$T/scripts" "$T/tests"
	cp -a "$ROOT/msm89xx/image" "$ROOT/msm89xx/patches" "$ROOT/msm89xx/boards" "$ROOT/msm89xx/files" "$T/msm89xx/"
	cp "$ROOT/msm89xx/diffconfig-common" "$T/msm89xx/"
	install -D "$ROOT/msm89xx/base-files/etc/uci-defaults/94-lcd-colour-order" \
		"$T/msm89xx/base-files/etc/uci-defaults/94-lcd-colour-order"
	install -D "$ROOT/msm89xx/base-files/usr/share/board-profiles.sh" \
		"$T/msm89xx/base-files/usr/share/board-profiles.sh"
	install -D "$ROOT/msm89xx/base-files/usr/bin/board-profile" \
		"$T/msm89xx/base-files/usr/bin/board-profile"
	cp -a "$ROOT/.github/workflows" "$T/.github/"
	cp -a "$ROOT/tests/board-profile" "$T/tests/"
	cp "$TOOL" "$T/scripts/new-board.py"
	cp "$ROOT/scripts/board-profiles.py" "$T/scripts/board-profiles.py"
}

# run_tool <args...> -- sets RC, LAST
run_tool() {
	LAST=$(cd "$T" && python3 "$T/scripts/new-board.py" "$@" 2>&1)
	RC=$?
}

has() {
	if printf '%s' "$LAST" | grep -qF -- "$2"; then ok "$1"; else bad "$1 (no '$2' in the output)"; fi
}
lacks() {
	if printf '%s' "$LAST" | grep -qF -- "$2"; then bad "$1 (found '$2')"; else ok "$1"; fi
}
expect() {
	if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, want $2)"; fi
}
exists() {
	if [ -e "$T/$2" ]; then ok "$1"; else bad "$1"; fi
}
contains() { # contains <label> <file> <needle>
	if grep -qF -- "$3" "$T/$2" 2>/dev/null; then ok "$1"; else bad "$1"; fi
}

# ---- the checks -----------------------------------------------------------

t_inspect() {
	scratch
	run_tool --dtb "$DTB" --name probe --inspect
	expect "inspect exits 0" 0
	has "inspect names the board" "board     probe"
	has "inspect reports the compatible" "qcom,msm8916-mtp"
	if [ -e "$T/diffconfigs/probe" ]; then
		bad "inspect writes nothing"
	else
		ok "inspect writes nothing"
	fi
}

t_nomode() {
	scratch
	run_tool --dtb "$DTB" --name probe
	expect "no mode exits 0" 0
	has "no mode says nothing was written" "nothing written"
	if [ -e "$T/diffconfigs/probe" ]; then
		bad "no mode writes nothing"
	else
		ok "no mode writes nothing"
	fi
}

t_nameless() {
	scratch
	run_tool --dtb "$DTB" --inspect
	expect "a nameless DTB is refused" 1
	has "the refusal explains --name" "pass --name"
}

t_badref() {
	scratch
	run_tool --dtb "$DTB" --name probe --reference nosuchboard --write --no-branch
	expect "an unknown reference is refused" 1
	has "the refusal names the missing diffconfig" "no diffconfigs/nosuchboard"
	lacks "the refusal is not a traceback" "Traceback"
}

t_dts() {
	scratch
	dtc -I dtb -O dts "$DTB" -o "$TREE/probe.dts" 2>/dev/null
	run_tool --dtb "$TREE/probe.dts" --name probe --inspect
	expect "a .dts input works" 0
	has "the .dts input reports the same compatible" "qcom,msm8916-mtp"
	has "the .dts input reports the battery" "battery   yes"
}

# The tree is read in-process.  If a per-property fdtget call ever comes back,
# the tool still works -- it just takes eleven seconds -- so nothing else here
# would notice.  This does.
t_no_fdtget() {
	scratch
	mkdir -p "$TREE/shim"
	cat >"$TREE/shim/fdtget" <<EOF
#!/bin/sh
echo "\$*" >>"$TREE/shim/calls"
exit 1
EOF
	chmod +x "$TREE/shim/fdtget"
	PATH="$TREE/shim:$PATH" run_tool --dtb "$DTB" --name probe --inspect
	expect "inspect still exits 0 without fdtget" 0
	if [ -s "$TREE/shim/calls" ]; then
		bad "the tool never calls fdtget"
	else
		ok "the tool never calls fdtget"
	fi
}

t_write() {
	scratch
	local dts="msm89xx/files/arch/arm64/boot/dts/qcom/msm8916-generic-probe.dts"

	run_tool --dtb "$DTB" --name probe --reference mifib-v12 --write --no-branch --no-validate
	expect "a write exits 0" 0
	has "the write reports seven files" "wrote 7 files"

	exists "wrote the diffconfig" diffconfigs/probe
	exists "wrote the board DTS into files/" "$dts"
	contains "the 801 patch gains the dtb line" \
		msm89xx/patches/801-arm64-dts-qcom-add-devices-makefile.patch \
		msm8916-generic-probe.dtb
	contains "msm8916.mk gains the Device block" \
		msm89xx/image/msm8916.mk "define Device/generic-probe"
	contains "build.yml gains the board" .github/workflows/build.yml probe
	contains "the generated DTS keeps its TODOs" "$dts" TODO
	contains "the generated DTS reserves ramoops" "$dts" "&reserved_memory"
	contains "the generated DTS binds the charger" "$dts" "&pm8916_charger"
	contains "the generated DTS disables usbin" "$dts" "&pm8916_usbin"
	contains "the device block keeps the GPT fields" \
		msm89xx/image/msm8916.mk "GPT_TOT_SECTORS := 7634944"
	contains "the diffconfig selects the new device" diffconfigs/probe \
		CONFIG_TARGET_msm89xx_msm8916_DEVICE_generic-probe=y
	exists "wrote the board manifest" msm89xx/boards/probe.json
	if grep -q '"alias": "probe"' "$T/msm89xx/boards/probe.json"; then
		ok "the manifest records the new alias"
	else
		bad "the manifest records the new alias"
	fi
	if grep -q '"packages":' "$T/msm89xx/boards/probe.json"; then
		ok "the manifest records the package list"
	else
		bad "the manifest records the package list"
	fi
	contains "the generated profile database includes the board" \
		msm89xx/base-files/usr/share/board-profiles.sh "BP_NAME='probe'"
	if python3 "$T/scripts/board-profiles.py" --root "$T" check >/dev/null 2>&1; then
		ok "board-profiles validation accepts the generated board"
	else
		bad "board-profiles validation accepts the generated board"
	fi

	# The generated board has to satisfy the harness the tool itself runs.
	if bash "$T/tests/board-profile/run.sh" --root "$T" >/dev/null 2>&1; then
		ok "the harness accepts the generated board"
	else
		bad "the harness accepts the generated board"
	fi
}

t_twice() {
	scratch
	run_tool --dtb "$DTB" --name probe --reference mifib-v12 --write --no-branch --no-validate
	run_tool --dtb "$DTB" --name probe --reference mifib-v12 --write --no-branch --no-validate
	expect "a second write is refused" 1
	has "the refusal says the board already exists" "board probe already exists"
}

t_reset() {
	scratch
	cat >"$TREE/keys.dts" <<EOF
/dts-v1/;
/ {
	model = "Test Keys";
	compatible = "test,keys", "qcom,msm8916";
	tlmm: pinctrl@1000000 {
		#gpio-cells = <2>;
		gpio-controller;
	};
	gpio-keys {
		compatible = "gpio-keys";
		key_freset {
			label = "key_freset";
			gpios = <&tlmm 102 0>;
			linux,code = <216>;
		};
	};
};
EOF
	run_tool --dtb "$TREE/keys.dts" --name keys --inspect
	expect "a DTS with a reset key inspects" 0
	has "the reset key is detected" "gpio 102 key_freset"
	if printf '%s' "$LAST" | grep -qF "bias-pull-down"; then
		ok "the reset pin gets a bias"
	else
		bad "the reset pin gets a bias"
	fi
}

t_no_guard() {
	scratch
	cat >"$T/build.sh" <<EOF
#!/bin/sh
echo called >>"$TREE/guard_calls"
exit 1
EOF
	chmod +x "$T/build.sh"
	rm -f "$TREE/guard_calls"
	run_tool --dtb "$DTB" --name probe --reference mifib-v12 --write --no-branch
	expect "validation passes without the live-tree guard" 0
	if [ -s "$TREE/guard_calls" ]; then
		bad "the tool never calls build.sh guard"
	else
		ok "the tool never calls build.sh guard"
	fi
}

t_maintainer() {
	scratch
	run_tool --dtb "$DTB" --name probe --reference mifib-v12 \
		--maintainer @tester --write --no-branch --no-validate
	expect "a maintainer write exits 0" 0
	has "the write counts the registration files" "wrote 10 files"
	contains "MAINTAINERS gains the board" MAINTAINERS.md "\`probe\`"
	contains "CODEOWNERS gains the board" CODEOWNERS "diffconfigs/probe"
	contains "README gains the board" README.md "generic-probe"
	local row pipes
	row=$(grep -F '| `probe` |' "$T/MAINTAINERS.md" | tail -1)
	pipes=$(printf '%s' "$row" | tr -cd '|' | wc -c)
	if [ "$pipes" -eq 7 ]; then
		ok "the MAINTAINERS row has all six columns"
	else
		bad "the MAINTAINERS row has $pipes pipes, want 7"
	fi

	scratch
	run_tool --dtb "$DTB" --name probe --reference mifib-v12 \
		--maintainer @akbar-npj --write --no-branch --no-validate
	if grep -q '@akbar-npj @akbar-npj' "$T/CODEOWNERS"; then
		bad "CODEOWNERS does not duplicate the lead"
	else
		ok "CODEOWNERS does not duplicate the lead"
	fi
}

t_branch() {
	scratch
	(
		cd "$T" || exit 1
		git init -q
		git config user.email test@localhost
		git config user.name test
		git add -A
		git commit -qm base
		git update-ref refs/remotes/origin/staging-main HEAD
	)
	run_tool --dtb "$DTB" --name probe --reference mifib-v12 --write
	expect "an auto-branch write exits 0" 0
	if [ "$(cd "$T" && git branch --show-current)" = "test/probe" ]; then
		ok "the tool switches to test/probe"
	else
		bad "the tool switches to test/probe"
	fi
	if (cd "$T" && git log -1 --format=%s | grep -qF "board: add probe support"); then
		ok "the tool commits the board"
	else
		bad "the tool commits the board"
	fi
	if (cd "$T" && git status --porcelain -uno | grep -q .); then
		bad "the auto-branch commit leaves a clean tree"
	else
		ok "the auto-branch commit leaves a clean tree"
	fi
	# The delta is only the device selector: CONFIG_VERSION_* lives in
	# msm89xx/diffconfig-common, stamped from the `version` file.
	if grep -q '^CONFIG_VERSION_' "$T/diffconfigs/probe"; then
		bad "the delta carries no CONFIG_VERSION_* lines"
	else
		ok "the delta carries no CONFIG_VERSION_* lines"
	fi
}

# A vendor DTB lists every panel the platform can drive; the fitted one is
# the qcom,spi-pref-prim-pan phandle, and its glass size is in the node
# name, not in qcom,mdss-spi-panel-width/height (those are the framebuffer
# destination, 480x854 on a 128x128 glass).  The panel on spi@78b7000
# must come out on blsp_spi3 with its hardware CS (gpio10).
t_panel() {
	scratch
	cat >"$TREE/panel.dts" <<EOF
/dts-v1/;
/ {
	model = "Test Panel";
	compatible = "test,panel", "qcom,msm8916";
	tlmm: pinctrl@1000000 {
		#gpio-cells = <2>;
		gpio-controller;
	};
	soc {
		qcom,mdss_spi {
			compatible = "qcom,mdss-spi-display";
			qcom,platform-reset-gpio = <&tlmm 11 0>;
			qcom,platform-spi-dc-gpio = <&tlmm 30 0>;
		};
		qcom,mdss_mdp@1a00000 {
			compatible = "qcom,mdss_mdp";
			qcom,mdss_spi_st7735s_128128_cmd {
				qcom,mdss-spi-panel-name = "st7735s 128128 command mode spi panel";
				qcom,mdss-spi-panel-width = <480>;
				qcom,mdss-spi-panel-height = <854>;
				qcom,mdss-spi-bl-pmic-control-type = "bl_ctrl_wled";
			};
		};
		spi@78b7000 {
			compatible = "qcom,spi-qup-v2";
			qcom,mdss_spi_client@0 {
				compatible = "qcom,mdss-spi-client";
				reg = <0>;
				spi-max-frequency = <16000000>;
			};
		};
	};
};
EOF
	run_tool --dtb "$TREE/panel.dts" --name panelprobe --inspect
	expect "a panel DTS inspects" 0
	has "the panel is wired on blsp_spi3" "&blsp_spi3 {"
	has "the panel gets the st7735s compatible" 'compatible = "sitronix,st7735s-128128";'
	has "the panel gets the spi3 hardware CS" "cs-gpios = <&tlmm 10 GPIO_ACTIVE_LOW>;"
	has "the panel keeps its reset line" "reset-gpios = <&tlmm 11 GPIO_ACTIVE_HIGH>;"
	has "the panel keeps its dc line" "dc-gpios = <&tlmm 30 GPIO_ACTIVE_HIGH>;"
	has "the panel gets the MPP4 backlight" "backlight = <&lcd_backlight>;"
	lacks "a wired panel leaves no display TODO" "TODO display"
}

# The stock DTB carries no signal for the A2 (BAM) quiesce wedge, so the
# tool must not guess: with a baseband firmware string seen over ADB it
# emits a TODO naming the firmware, and without one it stays silent.
t_a2() {
	scratch
	cat >"$TREE/a2-check.py" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("nb", sys.argv[1])
nb = importlib.util.module_from_spec(spec); spec.loader.exec_module(nb)
info = nb.collect(nb.Fdt(sys.argv[2]))
warn = []
body, _ = nb.build_dts("probe", info, "probe", "Generic", warn, "x")
if "TODO A2 pin" in body:
    print("FAIL: no firmware evidence, but an A2 TODO was emitted"); sys.exit(1)
info["baseband_fw"] = "HM02_MODEM_V1.2"
body, _ = nb.build_dts("probe", info, "probe", "Generic", warn, "x")
if "TODO A2 pin" not in body or "HM02_MODEM_V1.2" not in body:
    print("FAIL: firmware evidence did not produce a named A2 TODO"); sys.exit(1)
if "\n&bam_dmux {" in body:
    print("FAIL: A2 pin was wired without verification"); sys.exit(1)
EOF
	if python3 -I "$TREE/a2-check.py" "$T/scripts/new-board.py" "$DTB" >/dev/null 2>&1; then
		ok "A2 need is reported as a TODO, never guessed"
	else
		bad "A2 need is reported as a TODO, never guessed"
	fi
}

suite() {
	TOOL=$1
	T=$2
	t_a2
	t_panel
	t_inspect
	t_nomode
	t_nameless
	t_badref
	t_dts
	t_no_fdtget
	t_write
	t_twice
	t_reset
	t_no_guard
	t_maintainer
	t_branch
}

printf '== new-board tool ==\n'
suite "$TOOL_SRC" "$TREE/work"

if [ "$fail" -ne 0 ]; then
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

# --------------------------------------------------------------------------
# Self-check: each mutant must turn its targeted check red.
# --------------------------------------------------------------------------
if [ "$SELF_CHECK" -eq 1 ]; then
	printf '\n== self-check (mutants must be caught) ==\n'
	mutant() { # mutant <name> <check> <sed expression>
		local name=$1 check=$2 expr=$3 copy="$TREE/mutant.py"
		sed "$expr" "$TOOL_SRC" >"$copy"
		if [ "$(grep -c . "$copy")" -lt 100 ]; then
			bad "$name (sed produced a truncated script)"
			return
		fi
		if ( TOOL="$copy"; T="$TREE/m"; pass=0; fail=0; "$check" >/dev/null 2>&1
		  [ "$fail" -eq 0 ] ); then
			bad "$name (mutant survived)"
		else
			ok "$name caught"
		fi
	}

	mutant "--write is no longer required" t_nomode \
		's/^    if not args.write:$/    if False:/'
	mutant "a missing reference raises instead of dying" t_badref \
		's/^    if not os.path.exists(ref_path):$/    if False:/'
	mutant "the diffconfig is not written" t_write \
		's/^    open(diffconfig, "w").write(conf)$/    pass/'
	mutant "the board DTS is not written" t_write \
		's/^    open(os.path.join(root, dts_path), "w").write(body)$/    pass/'
	mutant "spi@78b7000 is wired to the wrong bus" t_panel \
		's/0x78b7000: "blsp_spi3",/0x78b7000: "blsp_spi5",/'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]

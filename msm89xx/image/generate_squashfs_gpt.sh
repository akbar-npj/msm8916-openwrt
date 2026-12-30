#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Generate GPT image for MSM8916 eMMC.
#
# The eMMC size differs between devices, so the total sector count is taken
# from the TOT_SECTORS environment variable (set per device via
# GPT_TOT_SECTORS in msm8916.mk); it defaults to the 4 GB part fitted to the
# hmuf02v5 / uf02 / ufi001b / uz801 sticks.
#
# To read TOT_SECTORS from a live device:
#   HEX=$(edl printgpt 2>&1 | sed -n 's/.*sectors:\(0x[0-9A-Fa-f]\+\).*/\1/p' | tail -n1)
#   TOT_SECTORS=$((HEX))
# or, from a booted OpenWrt on the device:
#   cat /sys/block/mmcblk0/size

set -e

OUTFILE=${1:-gpt_both0.bin}
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT
IMG="${TMPDIR}/gpt.img"

# Total size in 512B sectors
TOT_SECTORS=${TOT_SECTORS:-7569408}

# GPT boundaries
FIRST_LBA=34
LAST_LBA=$((TOT_SECTORS - 34))

# rootfs: 128 MiB = 262144 sectors
ROOTFS_START=348194
ROOTFS_SIZE=262144
ROOTFS_END=$((ROOTFS_START + ROOTFS_SIZE - 1))

# The splash partition is kept in the OpenWrt layout too: aboot looks it up
# by name to show the boot logo, and dropping it from the GPT leaves aboot
# without a splash to display. It is appended AFTER rootfs_data (like misc
# and recovery) so every partition number up to p14 stays put -- CMDLINE
# pins root=/dev/mmcblk0p14. flash.sh saves the stock splash before the
# repartition and writes it back into this partition; a source layout with
# no splash simply skips both steps.
SPLASH_SIZE=20480     # 10 MiB,  matches the stock Android layout
MISC_SIZE=2048        # 1 MiB,   matches the stock Android layout
RECOVERY_SIZE=32768   # 16 MiB,  matches the stock Android layout
if [ -n "${RECOVERY:-}" ] && [ "${RECOVERY}" != "0" ]; then
	RESERVED=$((MISC_SIZE + RECOVERY_SIZE + SPLASH_SIZE))
else
	RESERVED=$SPLASH_SIZE
fi

# rootfs_data: remaining space, less the tail carved out for the partitions
# appended after it (misc + recovery when enabled, plus splash).
ROOTFSDATA_START=$((ROOTFS_END + 1))
ROOTFSDATA_SIZE=$((LAST_LBA - ROOTFSDATA_START + 1 - RESERVED))

[ ${ROOTFSDATA_SIZE} -gt 0 ] || { echo "ERROR: No space for rootfs_data"; exit 1; }

ROOTFSDATA_LINE="gpt.img15 : start=${ROOTFSDATA_START}, size=${ROOTFSDATA_SIZE}, type=1B81E7E6-F50D-419B-A739-2AEEF8DA3335, name=\"rootfs_data\""
if [ -n "${RECOVERY:-}" ] && [ "${RECOVERY}" != "0" ]; then
	MISC_START=$((ROOTFSDATA_START + ROOTFSDATA_SIZE))
	RECOVERY_START=$((MISC_START + MISC_SIZE))
	SPLASH_START=$((RECOVERY_START + RECOVERY_SIZE))
	EXTRA_PARTS="gpt.img16 : start=${MISC_START}, size=${MISC_SIZE}, type=20117F86-E985-4357-B9EE-374BC1D8487D, name=\"misc\"
gpt.img17 : start=${RECOVERY_START}, size=${RECOVERY_SIZE}, type=20117F86-E985-4357-B9EE-374BC1D8487D, name=\"recovery\"
gpt.img18 : start=${SPLASH_START}, size=${SPLASH_SIZE}, type=20117F86-E985-4357-B9EE-374BC1D8487D, name=\"splash\""
else
	SPLASH_START=$((ROOTFSDATA_START + ROOTFSDATA_SIZE))
	EXTRA_PARTS="gpt.img16 : start=${SPLASH_START}, size=${SPLASH_SIZE}, type=20117F86-E985-4357-B9EE-374BC1D8487D, name=\"splash\""
fi

truncate -s $((TOT_SECTORS * 512)) "${IMG}"

sfdisk "${IMG}" <<EOF
label: gpt
label-id: DB708ACF-2E04-8DE2-BAFE-30C9B26444C5
unit: sectors
first-lba: ${FIRST_LBA}
last-lba: ${LAST_LBA}
sector-size: 512

gpt.img1  : start=4096, size=2, type=57B90A16-22C9-E33B-8F5D-0E81686A68CB, name="fsc"
gpt.img2  : start=4098, size=3072, type=638FF8E2-22C9-E33B-8F5D-0E81686A68CB, name="fsg"
gpt.img3  : start=7170, size=131072, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="modem"
gpt.img4  : start=138242, size=3072, type=EBBEADAF-22C9-E33B-8F5D-0E81686A68CB, name="modemst1"
gpt.img5  : start=141314, size=3072, type=0A288B1F-22C9-E33B-8F5D-0E81686A68CB, name="modemst2"
gpt.img6  : start=144386, size=65536, type=6C95E238-E343-4BA8-B489-8681ED22AD0B, name="persist"
gpt.img7  : start=209922, size=32, type=303E6AC3-AF15-4C54-9E9B-D9A8FBECF401, name="sec"
gpt.img8  : start=209954, size=1024, type=E1A6A689-0C8D-4CC6-B4E8-55A4320FBD8A, name="hyp"
gpt.img9  : start=210978, size=1024, type=098DF793-D712-413D-9D4E-89D711772228, name="rpm"
gpt.img10 : start=212002, size=1024, type=DEA0BA2C-CBDD-4805-B4F9-F428251C3E98, name="sbl1"
gpt.img11 : start=213026, size=2048, type=A053AA7F-40B8-4B1C-BA08-2F68AC71A4F4, name="tz"
gpt.img12 : start=215074, size=2048, type=400FFDCD-22E0-47E7-9A23-F16ED9382388, name="aboot"
gpt.img13 : start=217122, size=131072, type=20117F86-E985-4357-B9EE-374BC1D8487D, name="boot"
gpt.img14 : start=${ROOTFS_START}, size=${ROOTFS_SIZE}, type=1B81E7E6-F50D-419B-A739-2AEEF8DA3335, name="rootfs"
${ROOTFSDATA_LINE}
${EXTRA_PARTS}
EOF

# Assemble gpt_both0.bin: primary header+entries + backup header
dd if="${IMG}" of="${OUTFILE}" bs=512 count=34
dd if="${IMG}" bs=512 skip=2 count=32 >> "${OUTFILE}"
dd if="${IMG}" bs=512 skip=$((TOT_SECTORS - 1)) count=1 >> "${OUTFILE}"

echo "Generated: ${OUTFILE}"

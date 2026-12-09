#!/usr/bin/env bash
# Build the DP105F microSD image. Called from the Nix derivation —
# variables are substituted by Nix:
#   @bootPartition@ — path to the shared boot partition image
#   @squashfs@      — path to squashfs image directory (contains rootfs.squashfs)
#   @out@           — Nix output path
# shellcheck disable=SC2154  # Variables are injected by Nix substitute
set -euo pipefail

# ── Partition layout (sizes in MiB) ─────────────────────────────────────────
#
# Offset     Size       Content
# 0          16 MiB     (unused — deliberately no Rockchip boot blobs: the
#                        BootROM must keep booting the stock eMMC chain,
#                        which chain-loads our U-Boot from the stock boot
#                        partition; see nix/chainload-dp105f.nix)
# 16 MiB     128 MiB    boot slot A (vfat) — kernel + DTB + boot.scr
# 144 MiB    1024 MiB   rootfs slot A (squashfs, Linux root aarch64 type)
# Slot B and /data are created by initrd systemd-repart on first boot,
# using the remaining card space, exactly like the eMMC boards.

XBOOTLDR_TYPE_GUID=@bootTypeGuid@
ROOT_ARM64_TYPE_GUID=@rootfsTypeGuid@

BOOT_A_START_MIB=@bootStartMiB@
BOOT_A_SIZE_MIB=@bootSizeMiB@
ROOTFS_A_START_MIB=@rootfsStartMiB@
ROOTFS_A_SIZE_MIB=@rootfsSizeMiB@

# Total image size: end of rootfs-a plus slack for the backup GPT header/table.
GPT_TAIL_SLACK_MIB=@gptTailSlackMiB@
IMAGE_SIZE_MIB=$((ROOTFS_A_START_MIB + ROOTFS_A_SIZE_MIB + GPT_TAIL_SLACK_MIB))

log() { echo "[build-image-dp105f] $*"; }

mkdir -p "$out"
IMAGE="$out/@imageName@"

# ── Create sparse image file ────────────────────────────────────────────────

log "Creating ${IMAGE_SIZE_MIB} MiB sparse image..."
truncate -s "${IMAGE_SIZE_MIB}M" "$IMAGE"

# ── Create GPT partition table ──────────────────────────────────────────────

log "Creating GPT partition table..."
sfdisk "$IMAGE" <<EOF
label: gpt

start=${BOOT_A_START_MIB}MiB, size=${BOOT_A_SIZE_MIB}MiB, type=${XBOOTLDR_TYPE_GUID}, name="@bootLabelA@"
start=${ROOTFS_A_START_MIB}MiB, size=${ROOTFS_A_SIZE_MIB}MiB, type=${ROOT_ARM64_TYPE_GUID}, name="@rootfsLabelA@"
EOF

# Write boot vfat into the image at the correct offset
log "Writing shared boot filesystem to boot slot A..."
dd if="@bootPartition@/boot.vfat" of="$IMAGE" bs=1M seek="${BOOT_A_START_MIB}" conv=notrunc status=none

# ── Write squashfs to rootfs slot A ─────────────────────────────────────────

log "Writing squashfs to rootfs slot A..."
dd if="@squashfs@/rootfs.squashfs" of="$IMAGE" bs=1M seek="${ROOTFS_A_START_MIB}" conv=notrunc status=none

# ── Summary ─────────────────────────────────────────────────────────────────

ACTUAL_SIZE=$(stat -c%s "$IMAGE" 2>/dev/null || stat -f%z "$IMAGE")
log ""
log "=== Image build complete ==="
log ""
log "Image: $IMAGE"
log "Size: $((ACTUAL_SIZE / 1024 / 1024)) MiB"
log ""
log "Partition layout:"
log "  boot-a   (vfat, ${BOOT_A_SIZE_MIB} MiB)  — kernel + DTB + boot.scr"
log "  rootfs-a (${ROOTFS_A_SIZE_MIB} MiB)       — squashfs deployed"
log "  @bootLabelB@   (vfat, ${BOOT_A_SIZE_MIB} MiB)  — created on first boot by initrd systemd-repart"
log "  @rootfsLabelB@ (${ROOTFS_A_SIZE_MIB} MiB)       — created on first boot by initrd systemd-repart"
log "  data     — created on first boot by initrd systemd-repart"
log ""
log "Write to a microSD card with: dd if=$IMAGE of=/dev/mmcblkN bs=4M status=progress"
log "The frame's stock eMMC is not touched by this image."

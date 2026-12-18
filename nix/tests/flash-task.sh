#!/usr/bin/env bash
set -euo pipefail
: "${TEST_REPO:?Expected an isolated build-config-workflow fixture}"
fake_bin="$TEST_REPO/fake-bin"
sd_image=.gcroots/dp105f/current/image/atomixos-dp105f-26.05.img

# Exercise the real task with all device discovery, writes and side effects stubbed.
(
	cd "$TEST_REPO"
	flash=.mise/tasks/flash/_default
	export REAL_CAT
	REAL_CAT=$(command -v cat)
	printf '#!%s\n' "$BASH" >"$fake_bin/mock-device"
	cat >>"$fake_bin/mock-device" <<'EOF'
set -eu
tool=${0##*/}
echo "$tool $*" >>devices.log
case "$tool $*" in
  'uname -s') echo "${HOST_OS:-Darwin}" ;;
  'diskutil list external')
    echo '/dev/disk91 (external, physical):'
    echo '   0: GPT *16 GB disk91'
    if [[ ${SECOND_DISK:-} ]]; then
      echo '/dev/disk92 (external, physical):'
      echo '   0: GPT *32 GB disk92'
    fi
    ;;
  'diskutil info /') echo '   Device Node: /dev/disk0s1' ;;
  'diskutil info /dev/disk9'*)
    echo '   Whole: Yes'
    echo '   Removable Media: Removable'
    if [[ ${SWAP_DISK:-} ]] && grep -q '^diskutil unmountDisk ' devices.log; then
      PROTOCOL=USB
    fi
    echo "   Protocol: ${PROTOCOL-USB}"
    ;;
  'diskutil list /dev/disk9'*) echo "   1: Linux ${PARTLABEL-boot-a} 128 MB disk92s1" ;;
  'diskutil unmountDisk '*) exit "${UNMOUNT_STATUS:-0}" ;;
  'cat /sys/class/block/mmcblk91/device/type') echo "${CARD_TYPE:-MMC}" ;;
  'cat '*) exec "$REAL_CAT" "$@" ;;
  'lsblk -ndo TYPE '*) echo "${DISK_TYPE:-disk}" ;;
  'lsblk -nlpo MOUNTPOINT '* | 'lsblk -nlpo FSTYPE '*) ;;
  'lsblk -nrpo NAME,PARTLABEL /dev/mmcblk91') echo "/dev/mmcblk91p1 ${PARTLABEL:-boot}" ;;
  'diskutil eject '* | 'sync ' | 'sudo dd '* | 'dd '*) ;;
  *) exit 1 ;;
esac
EOF
	chmod +x "$fake_bin/mock-device"
	for tool in uname diskutil sudo dd sync lsblk cat; do
		ln -s mock-device "$fake_bin/$tool"
	done
	# The Linux cases use synthetic whole disks, even on Darwin builders.
	test() {
		if [[ "$*" == "-b /dev/mmcblk91" || "$*" == "-b /dev/sdz" ]]; then
			return 0
		fi
		builtin test "$@"
	}
	export -f test
	export usage_yes=true
	run_flash() {
		: >devices.log
		usage_board=$1 usage_disk=$2 usage_image=${3:-} "$BASH" "$flash" </dev/null >flash.log 2>&1
	}
	refuse_flash() {
		local expected=$1
		shift
		if run_flash "$@"; then
			echo "flash unexpectedly succeeded: $*" >&2
			exit 1
		fi
		grep -F "$expected" flash.log
		if grep -E '^(sudo|dd|sync|diskutil list external|diskutil eject) ' devices.log; then
			echo "unsafe device operation: $*" >&2
			exit 1
		fi
	}

	refuse_flash 'Builds exist for: rock64 cm3 dp105f' '' ''
	refuse_flash 'unsupported board' unknown '' "$sd_image"
	refuse_flash 'requires an explicit microSD disk' dp105f ''
	SECOND_DISK=1 refuse_flash 'requires an explicit microSD disk' dp105f ''
	refuse_flash 'USB recovery' dp105f /dev/disk91
	PROTOCOL='' refuse_flash 'USB recovery' dp105f /dev/disk91
	HOST_OS=Linux refuse_flash 'Not a block device' cm3 /dev/mistyped
	HOST_OS=Linux DISK_TYPE=part refuse_flash 'Not a whole disk' cm3 /dev/sdz
	HOST_OS=Linux refuse_flash 'USB recovery' dp105f /dev/sdz
	HOST_OS=Linux refuse_flash 'type SD' dp105f /dev/mmcblk91
	HOST_OS=Linux CARD_TYPE=SD refuse_flash 'stock eMMC partitions' dp105f /dev/mmcblk91
	PROTOCOL='Secure Digital' refuse_flash 'whole removable' dp105f /dev/disk92s1
	for label in boot resource recovery userdata; do
		PROTOCOL='Secure Digital' PARTLABEL=$label refuse_flash 'stock eMMC partitions' dp105f /dev/disk92
	done
	PROTOCOL='Secure Digital' UNMOUNT_STATUS=1 refuse_flash 'failed to unmount' dp105f /dev/disk92
	PROTOCOL='Secure Digital' SWAP_DISK=1 refuse_flash 'USB recovery' dp105f /dev/disk92

	cp "$sd_image" renamed.img
	refuse_flash 'require --board dp105f' '' /dev/disk91 renamed.img
	refuse_flash 'require --board dp105f' rock64 /dev/disk91 renamed.img
	gzip -c renamed.img >renamed.img.gz
	refuse_flash 'require --board dp105f' '' /dev/disk91 renamed.img.gz
	refuse_flash 'without a raw bootloader' dp105f /dev/disk92 .gcroots/cm3/current/image/atomixos-cm3-26.05.img
	printf 'ANDROID!' >frame156-chainload.img
	refuse_flash 'stock boot partition' '' /dev/disk91 frame156-chainload.img
	printf 'ANDROID!' >renamed.img
	refuse_flash 'stock boot partition' '' /dev/disk91 renamed.img
	refuse_flash 'stock boot partition' dp105f /dev/disk92 renamed.img
	gzip -c renamed.img >renamed.img.gz
	refuse_flash 'stock boot partition' '' /dev/disk91 renamed.img.gz
	# An existing AtomixOS microSD card has a FAT volume named BOOT.
	PROTOCOL='Secure Digital' PARTLABEL=BOOT run_flash dp105f /dev/disk92
	grep -Fx "sudo dd if=$sd_image of=/dev/rdisk92 bs=4m status=progress" devices.log
	grep -F 'microSD card' flash.log

	# A generic partition label and a renamed gateway image do not change its contents.
	cp .gcroots/cm3/current/image/atomixos-cm3-26.05.img dp105f-chainload-backup.img
	PARTLABEL='EFI system partition' run_flash cm3 /dev/disk91 dp105f-chainload-backup.img
	grep -F 'sudo dd if=dp105f-chainload-backup.img ' devices.log

	# Gateway discovery still works, including automatic selection of a sole build.
	# A gateway build can be the only image when the frame enters recovery.
	if PARTLABEL=resource run_flash cm3 ''; then
		echo "gateway auto-selection accepted stock eMMC" >&2
		exit 1
	fi
	grep -F 'stock eMMC partitions' flash.log
	grep -Fx 'diskutil list external' devices.log
	if grep -E '^(sudo|dd|sync|diskutil unmountDisk|diskutil eject) ' devices.log; then
		exit 1
	fi
	run_flash cm3 ''
	grep -F 'sudo dd if=.gcroots/cm3/current/image/atomixos-cm3-26.05.img of=/dev/rdisk91 ' devices.log
	mv .gcroots/cm3 cm3-only
	mv .gcroots/rock64 rock64-only
	# A sole frame build must be rejected before reading even a malformed header.
	printf 'invalid' >"$sd_image"
	refuse_flash 'requires --board dp105f' '' ''
	refuse_flash 'requires --board dp105f' '' /dev/disk91
	test ! -s devices.log
	mv .gcroots/dp105f dp105f-only
	mv rock64-only .gcroots/rock64
	run_flash '' ''
	grep -F 'Using the only built board: rock64' flash.log
	grep -F 'sudo dd if=.gcroots/rock64/current/image/atomixos-rock64-26.05.img of=/dev/rdisk91 ' devices.log
)

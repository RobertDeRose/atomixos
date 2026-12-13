#!/usr/bin/env bash
set -euo pipefail

: "${TEST_REPO:?TEST_REPO must name the isolated test repository}"
TEST_REPO=$(cd -- "$TEST_REPO" && pwd -P)
export TEST_REPO

fake_bin="$TEST_REPO/fake-bin"
log="$TEST_REPO/nix.log"
mkdir -p "$fake_bin" "$TEST_REPO/scripts"
: >"$log"

printf '#!%s\n' "$BASH" >"$fake_bin/nix"
cat >>"$fake_bin/nix" <<'EOF'
set -euo pipefail
printf 'dev=%s args=%s\n' "${ATOMIXOS_BUILD_DEV_CONFIG:-<unset>}" "$*" >>"${NIX_LOG:?}"

# The trailing space lets a pattern match a whole final argument.
if [[ "${NIX_FAIL_MATCH:-}" && "$* " == *"$NIX_FAIL_MATCH"* ]]; then
  exit 23
fi

if [[ "${1:-}" == eval ]]; then
  printf '%s\n' 0123456789abcdef
  exit 0
fi

output=
previous=
for argument in "$@"; do
  if [[ "$previous" == -o ]]; then
    output=$argument
    break
  fi
  previous=$argument
done

if [[ "$output" ]]; then
  installable=${2:-}
  if [[ "$installable" == /* ]]; then
    # Building an existing store path only (re)links it as a GC root.
    target=$installable
  else
    name=${installable#.#}
    target="$TEST_REPO/fake-output-${name//\//-}${FAKE_GENERATION:+-$FAKE_GENERATION}"
    mkdir -p "$target"
    case "$name" in
      rock64 | cm3 | dp105f)
        mkdir -p "$target/image" "$target/rauc-bundle" "$target/uboot"
        # GPT signature at sector 1, raw loader only on gateways at sector 64.
        {
          head -c 512 /dev/zero
          printf 'EFI PART'
          head -c $((64 * 512 - 520)) /dev/zero
          if [[ $name == dp105f ]]; then
            head -c 4 /dev/zero
          else
            printf 'RK33'
          fi
        } >"$target/image/atomixos-$name-26.05.img"
        touch "$target/rauc-bundle/$name.raucb"
        ;;
    esac
  fi
  printf '%s\n' "$output" >>"$TEST_REPO/retained.log"
  rm -f "$output"
  ln -s "$target" "$output"
fi
EOF
printf '#!%s\n' "$BASH" >"$fake_bin/mise"
cat >>"$fake_bin/mise" <<'EOF'
exit 0
EOF
printf '#!%s\n' "$BASH" >"$fake_bin/limactl"
cat >>"$fake_bin/limactl" <<'EOF'
set -euo pipefail
printf 'lima=%s\n' "$*" >>"${NIX_LOG:?}"
while (($#)) && [[ "$1" != -- ]]; do
  shift
done
shift
exec "$@"
EOF
chmod +x "$fake_bin/nix" "$fake_bin/mise" "$fake_bin/limactl"

export NIX_LOG="$log"
export PATH="$fake_bin:$PATH"

# Caller-selected transport is removed when the repository has no local overlay.
: >"$log"
ATOMIXOS_BUILD_DEV_CONFIG=/tmp/untrusted \
	"$TEST_REPO/scripts/nix-with-build-config.sh" build .#rock64.image --no-link \
	>"$TEST_REPO/default.out" 2>"$TEST_REPO/default.err"
test ! -s "$TEST_REPO/default.err"
grep -Fx 'dev=<unset> args=build .#rock64.image --no-link' "$log"

# A repository-root overlay is selected automatically, warned about first, and evaluated impurely.
printf '%s\n' '[watchdog]' 'enable_hardware = true' >"$TEST_REPO/build.dev.toml"
: >"$log"
"$TEST_REPO/scripts/nix-with-build-config.sh" flake check \
	>"$TEST_REPO/override.out" 2>"$TEST_REPO/override.err"
grep -Fx 'WARNING: applying local build.dev.toml overrides; outputs will be marked -dev.' \
	"$TEST_REPO/override.err"
grep -Fx "dev=$TEST_REPO/build.dev.toml args=flake check --impure" "$log"
rm "$TEST_REPO/build.dev.toml"

# Full-build validation happens before retained links change; a failure at either build step publishes nothing.
for failing in toplevel '.#rock64 -o'; do
	: >"$log"
	if (cd "$TEST_REPO" && usage_board=rock64 NIX_FAIL_MATCH=$failing ./scripts/build.sh); then
		echo "full build unexpectedly succeeded" >&2
		exit 1
	fi
	head -n 1 "$log" | grep -F 'args=eval .#lib.effectiveBuildConfiguration.policySHA256 --raw'
	for link in current previous toplevel current.new toplevel.new; do
		test ! -e "$TEST_REPO/.gcroots/rock64/$link"
		test ! -L "$TEST_REPO/.gcroots/rock64/$link"
	done
done

# A successful ROCK64 build publishes its board folder.
: >"$log"
: >"$TEST_REPO/retained.log"
(cd "$TEST_REPO" && usage_board=rock64 ./scripts/build.sh) >"$TEST_REPO/rock64.out"
grep -F 'args=build .#nixosConfigurations.rock64.config.system.build.toplevel -o .gcroots/rock64/toplevel.new' "$log"
grep -F 'args=build .#rock64 -o .gcroots/rock64/current.new' "$log"
test -f "$TEST_REPO/.gcroots/rock64/current/image/atomixos-rock64-26.05.img"
test -f "$TEST_REPO/.gcroots/rock64/current/rauc-bundle/rock64.raucb"
test -d "$TEST_REPO/.gcroots/rock64/toplevel"
test ! -L "$TEST_REPO/.gcroots/rock64/previous"
test ! -e "$TEST_REPO/.gcroots/rock64/current.new"
test ! -e "$TEST_REPO/.gcroots/rock64/toplevel.new"
# Final links are written by nix build itself, so Nix registers them as GC roots.
grep -Fx '.gcroots/rock64/current' "$TEST_REPO/retained.log"
grep -Fx '.gcroots/rock64/toplevel' "$TEST_REPO/retained.log"
grep -F "Image: .gcroots/rock64/current/image/atomixos-rock64-26.05.img" "$TEST_REPO/rock64.out"

# Invalid boards are rejected before any evaluation or retained-root mutation.
rock64_target=$(readlink "$TEST_REPO/.gcroots/rock64/current")
: >"$log"
if (cd "$TEST_REPO" && usage_board=unknown ./scripts/build.sh) \
	>"$TEST_REPO/invalid-board.out" 2>"$TEST_REPO/invalid-board.err"; then
	echo "unknown board unexpectedly succeeded" >&2
	exit 1
fi
grep -Fx "ERROR: unsupported board 'unknown' (expected rock64, cm3 or dp105f)" "$TEST_REPO/invalid-board.err"
test ! -s "$log"

# A missing board is rejected rather than defaulting to ROCK64.
if (cd "$TEST_REPO" && ./scripts/build.sh) \
	>"$TEST_REPO/missing-board.out" 2>"$TEST_REPO/missing-board.err"; then
	echo "build without a board unexpectedly succeeded" >&2
	exit 1
fi
grep -Fx 'ERROR: choose a board with --board rock64|cm3|dp105f' "$TEST_REPO/missing-board.err"
test ! -s "$log"
test "$(readlink "$TEST_REPO/.gcroots/rock64/current")" = "$rock64_target"

# A failed CM3 build leaves ROCK64 roots intact and does not install CM3 roots.
: >"$log"
if (cd "$TEST_REPO" && usage_board=cm3 NIX_FAIL_MATCH='.#cm3 -o' ./scripts/build.sh); then
	echo "failed CM3 build unexpectedly succeeded" >&2
	exit 1
fi
test "$(readlink "$TEST_REPO/.gcroots/rock64/current")" = "$rock64_target"
test ! -L "$TEST_REPO/.gcroots/cm3/current"
test ! -e "$TEST_REPO/.gcroots/cm3/current.new"
test ! -e "$TEST_REPO/.gcroots/cm3/toplevel.new"

# CM3 builds its own board folder without touching ROCK64.
: >"$log"
(cd "$TEST_REPO" && usage_board=cm3 ./scripts/build.sh)
grep -F 'args=build .#nixosConfigurations.cm3.config.system.build.toplevel -o .gcroots/cm3/toplevel.new' "$log"
grep -F 'args=build .#cm3 -o .gcroots/cm3/current.new' "$log"
test -f "$TEST_REPO/.gcroots/cm3/current/image/atomixos-cm3-26.05.img"
test -f "$TEST_REPO/.gcroots/cm3/current/rauc-bundle/cm3.raucb"
test "$(readlink "$TEST_REPO/.gcroots/rock64/current")" = "$rock64_target"

# Rebuilding an unchanged CM3 keeps no duplicate previous; a new revision rotates only CM3.
cm3_target=$(readlink "$TEST_REPO/.gcroots/cm3/current")
(cd "$TEST_REPO" && usage_board=cm3 ./scripts/build.sh)
test ! -L "$TEST_REPO/.gcroots/cm3/previous"
test "$(readlink "$TEST_REPO/.gcroots/cm3/current")" = "$cm3_target"
: >"$TEST_REPO/retained.log"
(cd "$TEST_REPO" && usage_board=cm3 FAKE_GENERATION=next ./scripts/build.sh)
test "$(readlink "$TEST_REPO/.gcroots/cm3/previous")" = "$cm3_target"
test "$(readlink "$TEST_REPO/.gcroots/cm3/current")" != "$cm3_target"
grep -Fx '.gcroots/cm3/previous' "$TEST_REPO/retained.log"
test ! -e "$TEST_REPO/.gcroots/cm3/previous.new"
test "$(readlink "$TEST_REPO/.gcroots/rock64/current")" = "$rock64_target"

# An interrupted publish keeps the .new links, which are GC roots, so no build loses its root.
cm3_next_target=$(readlink "$TEST_REPO/.gcroots/cm3/current")
if (cd "$TEST_REPO" && usage_board=cm3 FAKE_GENERATION=third NIX_FAIL_MATCH='-o .gcroots/cm3/toplevel ' ./scripts/build.sh) \
	2>"$TEST_REPO/interrupted.err"; then
	echo "interrupted publish unexpectedly succeeded" >&2
	exit 1
fi
grep -F 'ERROR: publishing .gcroots/cm3 was interrupted' "$TEST_REPO/interrupted.err"
test "$(readlink "$TEST_REPO/.gcroots/cm3/previous.new")" = "$cm3_next_target"
test "$(readlink "$TEST_REPO/.gcroots/cm3/current")" = "$(readlink "$TEST_REPO/.gcroots/cm3/current.new")"
test -L "$TEST_REPO/.gcroots/cm3/toplevel.new"
test "$(readlink "$TEST_REPO/.gcroots/cm3/previous")" = "$cm3_target"
# The next build finishes the interrupted publish before building.
(cd "$TEST_REPO" && usage_board=cm3 FAKE_GENERATION=third ./scripts/build.sh)
test "$(readlink "$TEST_REPO/.gcroots/cm3/previous")" = "$cm3_next_target"
test "$(readlink "$TEST_REPO/.gcroots/cm3/current")" != "$cm3_next_target"
test ! -e "$TEST_REPO/.gcroots/cm3/previous.new"
test ! -e "$TEST_REPO/.gcroots/cm3/current.new"

# A dangling current link (its store path collected) is replaced without becoming previous.
rm "$TEST_REPO/.gcroots/rock64/current"
ln -s "$TEST_REPO/collected-store-path" "$TEST_REPO/.gcroots/rock64/current"
rm -f "$TEST_REPO/.gcroots/rock64/previous"
(cd "$TEST_REPO" && usage_board=rock64 ./scripts/build.sh)
test "$(readlink "$TEST_REPO/.gcroots/rock64/current")" = "$rock64_target"
test ! -L "$TEST_REPO/.gcroots/rock64/previous"

# Local-override exports cannot discard durable -dev filename identity.
printf '%s\n' '[watchdog]' 'enable_hardware = true' >"$TEST_REPO/build.dev.toml"
: >"$log"
if (cd "$TEST_REPO" && usage_board=rock64 usage_output="$TEST_REPO/atomixos.img" ./scripts/build.sh) \
	>"$TEST_REPO/export.out" 2>"$TEST_REPO/export.err"; then
	echo "local override export without -dev unexpectedly succeeded" >&2
	exit 1
fi
grep -F 'ERROR: local override output filename must include -dev: atomixos.img' \
	"$TEST_REPO/export.err"
test ! -e "$TEST_REPO/atomixos.img"
test ! -s "$log"
(cd "$TEST_REPO" && usage_board=rock64 usage_output="$TEST_REPO/atomixos-dev.img" ./scripts/build.sh) \
	>"$TEST_REPO/export-dev.out" 2>"$TEST_REPO/export-dev.err"
test -f "$TEST_REPO/atomixos-dev.img"

# Lima executes the same fixed-path wrapper inside the mounted repository.
: >"$log"
(cd "$TEST_REPO" && usage_board=cm3 usage_lima=true usage_vm=test-vm ./scripts/build.sh) \
	>"$TEST_REPO/lima.out" 2>"$TEST_REPO/lima.err"
grep -F 'WARNING: applying local build.dev.toml overrides; outputs will be marked -dev.' \
	"$TEST_REPO/lima.err"
grep -F "dev=$TEST_REPO/build.dev.toml args=eval .#lib.effectiveBuildConfiguration.policySHA256 --raw --impure" \
	"$log"
grep -F 'args=build .#cm3 -o .gcroots/cm3/current.new --impure' "$log"
rm "$TEST_REPO/build.dev.toml"

# DP105F has its own retained build alongside both gateways.
: >"$log"
(cd "$TEST_REPO" && usage_board=dp105f ./scripts/build.sh) >"$TEST_REPO/dp105f.out"
grep -Fx 'dev=<unset> args=build .#nixosConfigurations.dp105f.config.system.build.toplevel -o .gcroots/dp105f/toplevel.new --impure' "$log"
grep -Fx 'dev=<unset> args=build .#dp105f -o .gcroots/dp105f/current.new --impure' "$log"
sd_image=.gcroots/dp105f/current/image/atomixos-dp105f-26.05.img
test -f "$TEST_REPO/$sd_image"
test -f "$TEST_REPO/.gcroots/dp105f/current/rauc-bundle/dp105f.raucb"
test -d "$TEST_REPO/.gcroots/dp105f/toplevel"
grep -Fx "Image: $sd_image (0 MiB)" "$TEST_REPO/dp105f.out"
test "$(readlink "$TEST_REPO/.gcroots/rock64/current")" = "$rock64_target"
test "$(readlink "$TEST_REPO/.gcroots/cm3/current")" = "$cm3_target"

# Exercise the real task with all device discovery, writes and side effects stubbed.
(
	cd "$TEST_REPO"
	flash=.mise/tasks/flash/_default
	grep -Fx '#USAGE   choices "rock64" "cm3" "dp105f"' "$flash"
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
  'lsblk -nrpo NAME,PARTLABEL /dev/mmcblk91') echo "/dev/mmcblk91p1 ${PARTLABEL:-boot}" ;;
  'diskutil eject '* | 'sync ' | 'sudo dd '* | 'dd '*) ;;
  *) exit 1 ;;
esac
EOF
	chmod +x "$fake_bin/mock-device"
	for tool in uname diskutil sudo dd sync lsblk cat; do
		ln -s mock-device "$fake_bin/$tool"
	done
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
	refuse_flash 'expected rock64, cm3 or dp105f' unknown '' "$sd_image"
	refuse_flash 'requires an explicit microSD disk' dp105f ''
	SECOND_DISK=1 refuse_flash 'requires an explicit microSD disk' dp105f ''
	refuse_flash 'USB recovery' dp105f /dev/disk91
	PROTOCOL='' refuse_flash 'USB recovery' dp105f /dev/disk91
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
	touch frame156-chainload.img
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
	refuse_flash 'requires --board dp105f' '' ''
	refuse_flash 'requires --board dp105f' '' /dev/disk91
	mv .gcroots/dp105f dp105f-only
	mv rock64-only .gcroots/rock64
	run_flash '' ''
	grep -F 'Using the only built board: rock64' flash.log
	grep -F 'sudo dd if=.gcroots/rock64/current/image/atomixos-rock64-26.05.img of=/dev/rdisk91 ' devices.log
)

# The supported task matrix routes only configuration-bearing project commands.
grep -F '[tasks.check]' "$TEST_REPO/mise.toml"
grep -F 'run = "hk check -a"' "$TEST_REPO/mise.toml"
if grep -F '[tasks."nix:check"]' "$TEST_REPO/mise.toml"; then
	echo "unexpected duplicate nix:check task in mise configuration" >&2
	exit 1
fi
# Execute the standalone task commands with local Nix and Lima doubles.
: >"$log"
(cd "$TEST_REPO" && "$BUILD_ARTIFACTS")
for artifact in squashfs rauc-bundle boot-script; do
	grep -Fx "dev=<unset> args=build .#rock64.$artifact -o result-rock64-$artifact" "$log"
done
grep -Fx 'lima=shell frame-builder -- ./scripts/nix-with-build-config.sh build .#dp105f.chainload -o result-dp105f-chainload' "$log"
grep -Fx 'dev=<unset> args=build .#dp105f.chainload -o result-dp105f-chainload --impure' "$log"
grep -F './scripts/nix-with-build-config.sh build .#nixosConfigurations.bundle-test-vm' \
	"$TEST_REPO/mise.toml"
grep -F 'run = "./scripts/build.sh"' "$TEST_REPO/mise.toml"
grep -F 'flag "--board <board>" help="Target board" required=#true' "$TEST_REPO/mise.toml"
awk '/^\[tasks\.build\]$/ { build = 1; next } /^\[/ { build = 0 } build' "$TEST_REPO/mise.toml" |
	grep -Fx '  choices "rock64" "cm3" "dp105f"'
if grep -R -F 'nix-with-build-config.sh' "$TEST_REPO/.mise/tasks/e2e" "$TEST_REPO/.mise/tasks/serial"; then
	echo "excluded e2e or serial task unexpectedly uses local build policy" >&2
	exit 1
fi
for excluded_header in '[tasks._lima]' '[tasks.gc]'; do
	if awk -v header="$excluded_header" '
    $0 == header { inside = 1; next }
    inside && /^\[tasks\./ { exit }
    inside { print }
  ' "$TEST_REPO/mise.toml" | grep -F 'nix-with-build-config.sh'; then
		echo "excluded $excluded_header task unexpectedly uses local build policy" >&2
		exit 1
	fi
done

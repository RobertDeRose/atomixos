#!/usr/bin/env bash
# Import /boot/<target basename> once, preserving a saved copy on retries.
# Usage: import-boot-seed.sh <target> <group> required|optional
set -euo pipefail
target=$1
group=$2
policy=$3
source="/boot/${target##*/}"

if [[ -f "$target" && -s "$target" ]]; then
	exit 0
fi

mount -o ro /boot
trap 'umount /boot || exit 1' EXIT
if [[ ! -f "$source" || ! -s "$source" ]]; then
	if [[ "$policy" == optional ]]; then
		exit 0
	fi
	echo "Provide a nonempty ${source##*/} on the first FAT partition." >&2
	exit 1
fi

directory="${target%/*}"
install -d -m 0711 "$directory"
install -m 0640 -g "$group" "$source" "$target.new"
mv -fT "$target.new" "$target"
sync -f "$directory"

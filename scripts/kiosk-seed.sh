#!/usr/bin/env bash
# Retry incomplete FAT imports without replacing saved settings.
set -euo pipefail
wifi_config="$1"
dashboard="$2"
directory="${wifi_config%/*}"
install -d -m 0711 "$directory"
mount -o ro /boot
import_seed() {
	local target=$1 group=$2 source
	source="/boot/${target##*/}"
	if [[ ! -s "$target" && -f "$source" && -s "$source" ]]; then
		install -m 0640 -g "$group" "$source" "$target.new"
		mv -f "$target.new" "$target"
	fi
}
import_seed "$wifi_config" wpa_supplicant
import_seed "$dashboard" kiosk
umount /boot
if [[ ! -s "$wifi_config" ]]; then
	echo "Provide a nonempty wpa_supplicant.conf on the first FAT partition." >&2
	exit 1
fi
sync -f "$directory"

#!/usr/bin/env bash
# Shared by the retained build, standalone artifacts and flash selection.
read -r -a SUPPORTED_BOARDS <"$(dirname -- "${BASH_SOURCE[0]}")/boards.txt"

# Validate the target and show a pipe-separated list of choices on error.
require_board() {
	local candidate
	local IFS='|'
	for candidate in "${SUPPORTED_BOARDS[@]}"; do
		[[ $candidate == "$1" ]] && return 0
	done
	if [[ -n $1 ]]; then
		echo "ERROR: unsupported board '$1' (expected ${SUPPORTED_BOARDS[*]})" >&2
	else
		echo "ERROR: choose a board with --board ${SUPPORTED_BOARDS[*]}" >&2
	fi
	return 1
}

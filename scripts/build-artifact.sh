#!/usr/bin/env bash
# Build one standalone output through the same wrapper on the host or in Lima.
set -euo pipefail

board=$1
artifact=$2
# shellcheck source=/dev/null
source "$(dirname -- "${BASH_SOURCE[0]}")/boards.sh"
require_board "$board"
set -- ./scripts/nix-with-build-config.sh build ".#$board.$artifact" -o "result-$board-$artifact"
if [[ ${usage_lima:-false} == true ]]; then
	mise run _lima "${usage_vm:?mise must supply a Lima instance name}"
	exec limactl shell "$usage_vm" -- "$@"
fi
exec "$@"

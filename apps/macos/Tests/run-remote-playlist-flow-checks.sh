#!/bin/zsh
# Compiler preparation only. This runner never executes the model/player fixture.
set -euo pipefail
repo_root="${0:A:h:h:h:h}"
packet_root="$repo_root/artifacts/polish/mac-remote-playlist-M1-worker-2026-10-01"
case "${1:---verify}" in
  --verify) exec python3 "$packet_root/run_checks_12.py" ;;
  --run) exec python3 "$packet_root/run_checks_12.py" --run ;;
  *) print -u2 -- "Use --verify or --run. --run requires a separate frozen root compiler ACK; neither option runs tests."; exit 2 ;;
esac

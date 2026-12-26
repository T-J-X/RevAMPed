#!/bin/zsh
set -euo pipefail
repo_dir="${0:A:h:h}"
configuration="${1:-Provisional27}"
case "$configuration" in
  Provisional27|Release27_2) ;;
  *) print -u2 'Usage: scripts/run_macos.sh [Provisional27|Release27_2]'; exit 2 ;;
esac
app_path="$repo_dir/.build/macos/Build/Products/$configuration/RevAMPed.app"
if [[ ! -d "$app_path" ]]; then
  print -u2 "Build first: scripts/build_macos.sh $configuration"
  exit 1
fi
exec open "$app_path"

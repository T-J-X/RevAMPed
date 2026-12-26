#!/bin/zsh
set -euo pipefail
repo_dir="${0:A:h:h}"
configuration="${1:-Provisional27}"
case "$configuration" in
  Provisional27|Release27_2) ;;
  *) print -u2 'Usage: scripts/build_macos.sh [Provisional27|Release27_2]'; exit 2 ;;
esac
exec xcodebuild -project "$repo_dir/apps/macos/RevAMPed.xcodeproj" -scheme RevAMPedMac -configuration "$configuration" -destination 'platform=macOS,arch=arm64' -derivedDataPath "$repo_dir/.build/macos" build

#!/bin/bash
set -euo pipefail
unset CDPATH
umask 077
configuration=${1-Provisional27}
if (( $# > 1 )) || [[ $configuration != Provisional27 && $configuration != Release27_2 ]]; then
    echo 'Usage: scripts/build_macos.sh [Provisional27|Release27_2]' >&2
    exit 2
fi

repo=$(cd -P "$(dirname "$0")/.." && pwd -P)
parent=${REVAMPED_DERIVED_DATA_ROOT-${TMPDIR:-/tmp}}
if [[ $parent != /* || ! -d $parent ]]; then
    echo 'REVAMPED_DERIVED_DATA_ROOT or TMPDIR must name an existing absolute directory.' >&2
    exit 2
fi
parent=$(cd -P "$parent" && pwd -P)
# Physical paths can still have aliases, including a leading double slash.
# Compare the directory itself and each ancestor by filesystem identity.
ancestor=$parent
while :; do
    if [[ $ancestor -ef $repo ]]; then
        echo 'Choose a DerivedData parent outside the checkout.' >&2
        exit 2
    fi
    [[ $ancestor == / ]] && break
    ancestor=${ancestor%/*}
    ancestor=${ancestor:-/}
done
derived=$(mktemp -d "${parent%/}/RevAMPed-macOS.XXXXXXXX")
printf 'export REVAMPED_MAC_DERIVED_DATA=%q\n' "$derived" >&2
exec xcodebuild -project "$repo/apps/macos/RevAMPed.xcodeproj" -scheme RevAMPedMac \
    -configuration "$configuration" -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" build

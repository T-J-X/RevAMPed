#!/bin/bash
set -euo pipefail
unset CDPATH
configuration=${1-Provisional27}
if (( $# > 1 )) || [[ $configuration != Provisional27 && $configuration != Release27_2 ]]; then
    echo 'Usage: scripts/run_macos.sh [Provisional27|Release27_2]' >&2
    exit 2
fi

# Require the exact build, even if a prior .build/macos app is still present.
derived=${REVAMPED_MAC_DERIVED_DATA:-}
if [[ $derived != /* || ! -d $derived ]]; then
    echo "Set REVAMPED_MAC_DERIVED_DATA to the directory printed by scripts/build_macos.sh $configuration." >&2
    exit 2
fi
derived=$(cd -P "$derived" && pwd -P)
app="$derived/Build/Products/$configuration/RevAMPed.app"
binary="$app/Contents/MacOS/RevAMPed"
if [[ ! -f $binary || ! -x $binary || -L $binary || $(cd -P "$app/Contents/MacOS" && pwd -P) != "$app/Contents/MacOS" ]]; then
    echo "No complete $configuration app in the selected directory. Build with scripts/build_macos.sh $configuration first." >&2
    exit 1
fi
exec open "$app"

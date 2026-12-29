#!/bin/bash
set -euo pipefail
unset CDPATH
umask 077
usage() {
    echo 'Usage: scripts/build-ios.sh [build|test [-only-testing:RevAMPedUITests/NavigationTests[/testMethod]]]' >&2
    exit 2
}
action=${1-build}
if (( $# )); then shift; fi
case "$action" in
    build) (( $# == 0 )) || usage ;;
    test)
        # The only optional argument selects tests in the existing UI target.
        if (( $# )); then
            selector='^-only-testing:RevAMPedUITests(/NavigationTests(/test[A-Za-z0-9_]+)?)?$'
            (( $# == 1 )) || usage
            [[ $1 =~ $selector ]] || usage
        fi
        ;;
    *) usage ;;
esac
uuid='^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$'
if [[ ! ${REVAMPED_SIMULATOR_ID:-} =~ $uuid ]]; then
    echo 'Set REVAMPED_SIMULATOR_ID to one UUID from xcrun simctl list devices available.' >&2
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
derived=$(mktemp -d "${parent%/}/RevAMPed-ios.XXXXXXXX")
printf 'DerivedData: %s\n' "$derived" >&2
if [[ $action == test ]]; then set -- -resultBundlePath "$derived/Test.xcresult" "$@"; fi
exec xcodebuild -project "$repo/RevAMPed.xcodeproj" -scheme RevAMPed-Provisional27 \
    -configuration Provisional27 -destination "platform=iOS Simulator,id=$REVAMPED_SIMULATOR_ID" \
    -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- "$@" "$action"

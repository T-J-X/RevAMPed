#!/bin/bash
set -euo pipefail
meter_dir="$(cd "$(dirname "$0")" && pwd)"
package_dir="$(cd "$meter_dir/../.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/revamped-meter-probe.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
compiler_options=(-std=c11 -O2 -g -Wall -Wextra -Werror -mmacosx-version-min=27.0)
if [[ "${REVAMPED_METER_TSAN:-0}" == "1" ]]; then
    compiler_options+=(-O1 -fsanitize=thread)
fi
xcrun clang "${compiler_options[@]}" \
    -I "$package_dir/Sources/AudioDSP/include" \
    "$package_dir/Sources/AudioDSP/AudioDSP.c" "$meter_dir/MeterCoherenceProbe.c" \
    -framework MediaToolbox -framework AudioToolbox -framework CoreMedia -framework CoreFoundation \
    -o "$probe_dir/meter-coherence"
"$probe_dir/meter-coherence"

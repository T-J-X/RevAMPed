#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
temporary="$(mktemp -d)"
trap 'rm -rf -- "$temporary"' EXIT
compiler="${CC:-gcc}"
dsp=packages/PlaybackKit/Sources/AudioDSP
core=packages/RevAMPedDomain/Sources/PrismCore
sources=(-std=c11 -O2 -g -Wall -Wextra -Werror -I"$core/include" -I"$dsp/include"
         tests/NativeCore/RenderProbe.c tests/NativeCore/MeasuredBoundary.c "$dsp/AudioDSP.c" "$dsp/FinitePCM.c" "$core/PrismCore.c" -lm)
"$compiler" "${sources[@]}" -fno-builtin -DREV_CHECK_ALLOCATION \
  -Wl,--wrap=malloc,--wrap=calloc,--wrap=realloc,--wrap=free -o "$temporary/alloc"
"$temporary/alloc"
"$compiler" "${sources[@]}" -fno-omit-frame-pointer -fsanitize=address,undefined \
  -fno-sanitize-recover=all -no-pie -o "$temporary/sanitize"
ASAN_OPTIONS=detect_leaks=1 UBSAN_OPTIONS=halt_on_error=1 "$temporary/sanitize"
echo 'PASS AddressSanitizer and UndefinedBehaviorSanitizer'

# Compare two real render block schedules over the same bounded signal.
"$compiler" -std=c11 -O2 -Wall -Wextra -Werror -I"$dsp/include" \
  tests/NativeCore/EqualizerHeadroom.c "$dsp/AudioDSP.c" -lm -o "$temporary/headroom"
"$temporary/headroom"
"$compiler" -std=c11 -O2 -Wall -Wextra -Werror -I"$dsp/include" \
  tests/NativeCore/EqualizerResponse.c "$dsp/AudioDSP.c" -lm -o "$temporary/response"
"$temporary/response"

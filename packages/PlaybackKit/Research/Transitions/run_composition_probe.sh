#!/bin/zsh
set -eu
probe_dir=${0:A:h}
package_dir=${probe_dir:h:h}
output_dir=${1:-"$probe_dir/.build/composition-evidence"}
build_dir="$probe_dir/.build/composition"
mkdir -p "$build_dir/AudioDSP" "$output_dir"
printf 'module AudioDSP { header "%s/Sources/AudioDSP/include/AudioDSP.h" export * }\n' "$package_dir" > "$build_dir/AudioDSP/module.modulemap"
xcrun clang -std=c11 -O2 -target arm64-apple-macos27.0 -I "$package_dir/Sources/AudioDSP/include" \
    -c "$package_dir/Sources/AudioDSP/AudioDSP.c" -o "$build_dir/AudioDSP.o"
xcrun swiftc -swift-version 6 -parse-as-library -O -target arm64-apple-macos27.0 \
    -I "$build_dir/AudioDSP" "$probe_dir/CompositionProbe.swift" "$build_dir/AudioDSP.o" \
    -framework MediaToolbox -framework AudioToolbox -framework CoreMedia -o "$build_dir/composition-probe"
"$build_dir/composition-probe" "$output_dir"

#!/bin/zsh
set -eu
probe_dir=${0:A:h}
output_dir=${1:-"$probe_dir/.build/evidence"}
mkdir -p "$probe_dir/.build" "$output_dir"
xcrun swiftc -swift-version 6 -parse-as-library -O -target arm64-apple-macos27.0 \
    "$probe_dir/TransitionProbe.swift" -o "$probe_dir/.build/transition-probe"
"$probe_dir/.build/transition-probe" "$output_dir"

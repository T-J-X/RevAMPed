#!/bin/zsh
set -eu

collection_dir="${0:A:h:h}"
repository_dir="${collection_dir:h:h:h}"
check_dir="$(mktemp -d "${TMPDIR:-/tmp}/revamped-collection-check.XXXXXX")"
trap 'rm -rf "$check_dir"' EXIT
target_arch="$(uname -m)"
swift_flags=(-warnings-as-errors -swift-version 6 -target "${target_arch}-apple-macos27.0")

xcrun swiftc "${swift_flags[@]}" -emit-module -emit-library -module-name RevAMPedDomain \
    "$repository_dir/packages/RevAMPedDomain/Sources/RevAMPedDomain/"*.swift \
    -emit-module-path "$check_dir/RevAMPedDomain.swiftmodule" -o "$check_dir/libRevAMPedDomain.dylib"
xcrun swiftc "${swift_flags[@]}" -emit-module -emit-library -enable-testing -module-name LibraryStore \
    "$repository_dir/packages/LibraryStore/Sources/LibraryStore/"*.swift \
    -I "$check_dir" -L "$check_dir" -lRevAMPedDomain \
    -emit-module-path "$check_dir/LibraryStore.swiftmodule" -o "$check_dir/libLibraryStore.dylib"
cp "$collection_dir/Tests/LocalCollectionChecks.swift.fixture" "$check_dir/LocalCollectionChecks.swift"
xcrun swiftc "${swift_flags[@]}" -parse-as-library \
    "$collection_dir/LocalCollectionModel.swift" "$check_dir/LocalCollectionChecks.swift" \
    -I "$check_dir" -L "$check_dir" -lRevAMPedDomain -lLibraryStore \
    -Xlinker -rpath -Xlinker "$check_dir" -o "$check_dir/LocalCollectionChecks"
"$check_dir/LocalCollectionChecks"

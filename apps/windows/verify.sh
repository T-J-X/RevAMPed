#!/usr/bin/env bash
# Linux cross-build and portable, synthetic-only test wave. No service connections.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
export DOTNET_PROCESSOR_COUNT="${DOTNET_PROCESSOR_COUNT:-2}"
out="${1:-$PWD/.artifacts}"
mkdir -p "$out"
wave="$(mktemp -d "$(realpath "$out")/windows-XXXXXXXX")"
echo "Output: $wave"
core=../../packages/RevAMPedDomain/Sources/PrismCore
icon=../ios/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
native="$wave/native"
mkdir "$native"
cc -std=c99 -O2 -Wall -Wextra -Werror -fPIC -shared -I"$core/include" "$core/PrismCore.c" -o "$native/libPrismCore.so"
clang --target=x86_64-pc-windows-msvc -std=c99 -O2 -Wall -Wextra -Werror -ffreestanding -fno-stack-protector \
    -DPRISM_BUILD_DLL -I"$core/include" -c "$core/PrismCore.c" -o "$native/PrismCore.obj"
lld-link /dll /noentry /nodefaultlib /machine:x64 /Brepro "/out:$native/PrismCore.dll" "$native/PrismCore.obj"
objdump -p "$native/PrismCore.dll" | grep 'prism_recommend_v1'
dotnet --version
dotnet build Desktop/RevAMPed.Windows.csproj -c Release --artifacts-path "$wave" -m:1 -p:RestoreLockedMode=true -p:PrismDll="$native/PrismCore.dll" | tee "$wave/windows-build.log"
dotnet build Tests/RevAMPed.Tests.csproj -c Release --artifacts-path "$wave" -m:1 -p:RestoreLockedMode=true | tee "$wave/tests-build.log"
tests="$wave/bin/RevAMPed.Tests/release"
desktop="$wave/bin/RevAMPed.Windows/release_win-x64"
cmp "$native/PrismCore.dll" "$desktop/PrismCore.dll"
objdump -p "$desktop/libsodium.dll" | grep 'crypto_sign_ed25519_detached'
pkgs="${NUGET_PACKAGES:-$HOME/.nuget/packages}"
dotnet nuget verify "$pkgs/nsec.cryptography/26.4.0/nsec.cryptography.26.4.0.nupkg" \
    "$pkgs/libsodium/1.0.22/libsodium.1.0.22.nupkg" --all --verbosity normal > "$wave/package-verification.log"
(
    sha256sum Desktop/*.cs Desktop/*.xaml Desktop/*.csproj Desktop/*.manifest Listening/*.cs Listening/*.csproj \
        Tests/*.cs Tests/*.csproj */packages.lock.json Directory.Build.props verify.sh package_private.py "$icon" "$core/PrismCore.c" "$core/include/PrismCore.h" \
        ../../contracts/study-v1.json ../../contracts/prism-v1.json ../../contracts/search-v1.json ../../contracts/discovery-vectors-v1.json
) > "$wave/sources.sha256"
(cd "$desktop" && sha256sum *.exe *.dll *.json) > "$wave/binaries.sha256"
dotnet "$tests/RevAMPed.Tests.dll" --missing-core | tee "$wave/results.jsonl"
cp "$native/libPrismCore.so" "$tests/"
mkdir "$wave/no-signer"
cp "$tests"/RevAMPed.*.dll "$tests"/RevAMPed.Tests.*json "$tests/libPrismCore.so" "$wave/no-signer/"
dotnet "$wave/no-signer/RevAMPed.Tests.dll" --missing-signer | tee -a "$wave/results.jsonl"
dotnet "$tests/RevAMPed.Tests.dll" --package "$desktop" "$icon" | tee -a "$wave/results.jsonl"
echo "Cross-compiled files: $desktop"
echo "Windows desktop, UI, media sessions and audio output require Windows qualification."

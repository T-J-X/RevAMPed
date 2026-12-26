#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
SIMULATOR_ID=${REVAMPED_SIMULATOR_ID:-523617F4-0F62-4ABD-9A85-7D67D024E2B3}
exec xcodebuild -project RevAMPed.xcodeproj -scheme RevAMPed-Provisional27 -configuration Provisional27 -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -derivedDataPath artifacts/build CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- "$@"

#!/bin/zsh
# Manual TestFlight upload (internal testing only) for ASC app 6849569680.
#   BUILD_NUMBER=$(tf next-build --app 6849569680) heavy -- ./scripts/testflight.sh
set -euo pipefail
cd "${0:A:h}/.."
: "${BUILD_NUMBER:?set BUILD_NUMBER (use: tf next-build --app 6849569680)}"
# exportArchive needs system rsync; Homebrew rsync 3.x makes it "Copy failed".
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:$PATH"
xcodegen generate --quiet
xcodebuild archive -project AzDevOps.xcodeproj -scheme AzDevOps -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/AzDevOps.xcarchive \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" -allowProvisioningUpdates
xcodebuild -exportArchive -archivePath build/AzDevOps.xcarchive \
  -exportOptionsPlist scripts/ExportOptions.plist -exportPath build/export -allowProvisioningUpdates
echo "uploaded build ${BUILD_NUMBER}"

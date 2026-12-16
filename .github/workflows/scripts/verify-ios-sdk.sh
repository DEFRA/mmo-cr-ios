#!/usr/bin/env bash
# Fails fast if the selected Xcode's iOS SDK is older than App Store Connect accepts (ADR-0008).
set -euo pipefail

MIN_IOS_SDK_MAJOR="${MIN_IOS_SDK_MAJOR:-27}"

xcodebuild -version
sdk_version="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "iOS SDK: ${sdk_version} (minimum ${MIN_IOS_SDK_MAJOR})"

if (( ${sdk_version%%.*} < MIN_IOS_SDK_MAJOR )); then
  echo "::error::iOS SDK ${sdk_version} is older than ${MIN_IOS_SDK_MAJOR}; App Store Connect requires Xcode ${MIN_IOS_SDK_MAJOR}+ (the iOS ${MIN_IOS_SDK_MAJOR} SDK). Check the runs-on label." >&2
  exit 1
fi

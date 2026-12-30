#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
xcrun swiftc -O Shared/Models.swift Shared/DWD.swift Shared/MOSMIX.swift Shared/Blend.swift Shared/Consensus.swift Tests/main.swift -o "$work/selftest"
"$work/selftest" Tests/Fixtures
xcodebuild -project Sky.xcodeproj -target Sky -configuration Release -sdk iphoneos SYMROOT="$work/build" OBJROOT="$work/obj" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
mkdir "$work/Payload"
app="$work/Payload/Sky.app"
cp -R "$work/build/Release-iphoneos/Sky.app" "$app"
codesign --force --sign - --entitlements SkyWidget.entitlements "$app/PlugIns/SkyWidget.appex"
codesign --force --sign - --entitlements Sky.entitlements "$app"
codesign --verify --deep --strict "$app"
(cd "$work" && zip -qry VeloSky.ipa Payload)
unzip -tq "$work/VeloSky.ipa"
cp "$work/VeloSky.ipa" VeloSky.ipa
echo "$PWD/VeloSky.ipa"

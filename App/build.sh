#!/bin/sh
# Builds Remuse.app into App/build. Usage: ./build.sh
# This copy is for trying things out: Finder's menus and remuse:// links only open the app from the installer.
# make-installer.sh uses ./build.sh --installer <folder>, which builds the app with them into that folder.
# With a Developer ID profile, the app is signed for all Macs, runs on Apple silicon and Intel, and shares the TMDB key
# through iCloud Keychain. The profile is ~/Apple-Dev/Remuse*.provisionprofile, or set REMUSE_PROFILE.
set -e
cd "$(dirname "$0")"
installer=
if [ "$1" = --installer ]; then installer=${2:?"The folder is missing"}; fi
# In the macOS 27 SDK, @State is a macro. Its plugin was missing in the command line tools 27.2,
# so use the newest SDK without that macro. Set SDKROOT to choose an SDK yourself.
tools=$(xcode-select -p)
if [ -z "$SDKROOT" ] && [ -d "$tools/SDKs" ] && [ ! -e "$tools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
    needs_plugin() {
        grep -qs '"SwiftUIMacros", type: "StateMacro"' "$1"/System/Library/Frameworks/SwiftUICore.framework/Modules/SwiftUICore.swiftmodule/*-apple-macos.swiftinterface
    }
    if needs_plugin "$(xcrun --show-sdk-path)"; then
        for sdk in $(ls -d "$tools"/SDKs/MacOSX[0-9]*.sdk | sort -rV); do
            if ! needs_plugin "$sdk"; then export SDKROOT="$sdk"; break; fi
        done
        if [ -z "$SDKROOT" ]; then
            echo "The command line tools can't build SwiftUI apps: SwiftUIMacros is missing. Update them or install Xcode." >&2
            exit 1
        fi
        echo "Using $SDKROOT"
    fi
fi

# Developer ID: the profile names the team and the certificate, so neither is written down here
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
profile=$REMUSE_PROFILE
if [ -z "$profile" ]; then
    for p in "$HOME"/Apple-Dev/Remuse*.provisionprofile; do if [ -e "$p" ]; then profile=$p; fi; done
fi
identity=
if [ -n "$profile" ]; then
    security cms -D -i "$profile" -o "$work/profile.plist"
    certificate=$(plutil -extract DeveloperCertificates.0 raw -o - "$work/profile.plist" | base64 -D | shasum | cut -d ' ' -f 1 | tr a-f A-F)
    if security find-identity -v -p codesigning | grep -q "$certificate"; then
        identity=$certificate
    else
        echo "The certificate of $profile is not in the keychain, so the app is signed for this Mac only." >&2
    fi
fi

# Put together in the work folder. Finder and the Dock would remember an app without an icon if they saw it half finished.
final=${installer:-build}/Remuse.app
app=$work/Remuse.app
build() {  # Builds into a folder of its own and copies the programs to $work/<name>
    name=$1; shift
    for product in RemuxApp PgsToSrt; do swift build -c release --product $product "$@"; done
    mkdir "$work/$name"
    bin=$(swift build -c release --show-bin-path "$@")
    cp "$bin/RemuxApp" "$bin/PgsToSrt" "$work/$name/"
    strip -S -x "$work/$name/RemuxApp" "$work/$name/PgsToSrt"  # debug data contains the folder names of this Mac
    for product in RemuxApp PgsToSrt; do record_sdk "$work/$name/$product"; done
}
# macOS chooses the design of windows by the SDK noted in the program: the current one only from 26 on.
# With the command line tools 27.2 and an older SDK, 14.0 was noted instead of the SDK that was used.
sdk_version=$(plutil -extract Version raw -o - "$(xcrun --show-sdk-path)/SDKSettings.plist")
minimum=$(plutil -extract LSMinimumSystemVersion raw -o - Info.plist)
if [ "${sdk_version%%.*}" -lt 26 ]; then echo "Built with the macOS $sdk_version SDK, so Remuse gets the old window design. Install the macOS 26 SDK or newer." >&2; fi
record_sdk() {
    if ! vtool -show-build "$1" | grep -q "sdk $sdk_version\$"; then
        vtool -set-build-version macos "$minimum" "$sdk_version" -replace -output "$1.new" "$1" 2>/dev/null
        mv "$1.new" "$1"
    fi
    if ! vtool -show-build "$1" | grep -q "sdk $sdk_version\$"; then echo "The SDK could not be noted in $1." >&2; exit 1; fi
}
if [ -n "$identity" ]; then
    build arm64 --triple arm64-apple-macosx14.0 --scratch-path .build/arm64 & arm=$!
    build x86_64 --triple x86_64-apple-macosx14.0 --scratch-path .build/x86_64 & intel=$!
    wait $arm
    wait $intel
    mkdir "$work/app"
    for product in RemuxApp PgsToSrt; do lipo -create "$work/arm64/$product" "$work/x86_64/$product" -output "$work/app/$product"; done
else
    build app
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$work/app/RemuxApp" "$work/app/PgsToSrt" "$app/Contents/MacOS/"
# Converts Dolby Vision. MIT license, so it may be included.
# make-installer.sh reads the version here and tells when there is a newer one. Run the checks after changing it.
dovi_version=2.3.5
dovi_checksum=e001e9b9be079687edd29f069e10d3ad2018b9e94918832ba3f0dc9c8cea6dd6  # of the zip file
dovi=.build/dovi_tool-$dovi_version
if [ ! -x "$dovi/dovi_tool" ]; then
    mkdir -p "$dovi"
    curl -fsSL -o "$dovi/tool.zip" https://github.com/quietvoid/dovi_tool/releases/download/$dovi_version/dovi_tool-$dovi_version-universal-macOS.zip
    curl -fsSL -o "$dovi/LICENSE" https://raw.githubusercontent.com/quietvoid/dovi_tool/$dovi_version/LICENSE
    echo "$dovi_checksum  $dovi/tool.zip" | shasum -a 256 -c - >/dev/null
    unzip -qo "$dovi/tool.zip" -d "$dovi"
fi
cp "$dovi/dovi_tool" "$app/Contents/MacOS/"
cp "$dovi/LICENSE" "$app/Contents/Resources/dovi_tool-LICENSE.txt"
cp Sources/CXXHash/LICENSE "$app/Contents/Resources/xxHash-LICENSE.txt"
cp Info.plist "$app/Contents/Info.plist"
if [ -z "$installer" ]; then
    # Otherwise macOS may choose this copy instead of the one in Applications
    for key in NSServices CFBundleURLTypes CFBundleDocumentTypes; do plutil -remove $key "$app/Contents/Info.plist"; done
fi
# Version: year.month.commit, for example 2026.12.54f89d4. A "+" at the end means changes that are not committed yet.
# The build number counts the commits. Without Git, the numbers in Info.plist stay.
if commit=$(git rev-parse --short=7 HEAD 2>/dev/null); then
    version=$(date +%Y.%m).$commit
    if [ -n "$(git status --porcelain -- .)" ]; then version=$version+; fi
    plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD)" "$app/Contents/Info.plist"
    # Compared with the date of the latest release
    plutil -replace RemuseCommitDate -string "$(TZ=UTC git log -1 --date=format-local:%Y-%m-%dT%H:%M:%SZ --format=%cd)" "$app/Contents/Info.plist"
    echo "Version $version"
fi
cp Icon/AppIcon.icns "$app/Contents/Resources/"
if [ -n "$identity" ]; then
    cp "$profile" "$app/Contents/embedded.provisionprofile"
    xattr -c "$app/Contents/embedded.provisionprofile"
    team=$(plutil -extract TeamIdentifier.0 raw -o - "$work/profile.plist")
    id=$team.$(plutil -extract CFBundleIdentifier raw -o - Info.plist)
    cat > "$work/entitlements.plist" <<END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.application-identifier</key><string>$id</string>
<key>com.apple.developer.team-identifier</key><string>$team</string>
<key>keychain-access-groups</key><array><string>$id</string></array>
</dict></plist>
END
    for tool in PgsToSrt dovi_tool; do codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/MacOS/$tool"; done
    codesign --force --options runtime --timestamp --sign "$identity" --entitlements "$work/entitlements.plist" "$app"
else
    # Signed for this Mac only, without a developer account
    for tool in PgsToSrt dovi_tool; do codesign --force --sign - "$app/Contents/MacOS/$tool"; done
    codesign --force --sign - "$app"
fi
codesign --verify --deep --strict "$app"
mkdir -p "$(dirname "$final")"
rm -rf "$final"
mv "$app" "$final"
if [ -n "$installer" ]; then echo "Built: $final"; exit; fi
# Makes macOS read the icon again
touch "$final"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$final" || true
/System/Library/CoreServices/pbs -update || true  # Finder's menus
echo "Built: $PWD/$final"

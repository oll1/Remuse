#!/bin/sh
# Builds App/build/Remuse.dmg to install the signed app on other Macs, and publishes it as a GitHub release named after
# the version. Usage: ./make-installer.sh
# It is only published from main when everything is committed and pushed, so a release always matches the code on GitHub.
# Needs the Developer ID certificate and profile, see build.sh. Apple checks the disk image (notarization) when a login is
# saved as "remuse": xcrun notarytool store-credentials remuse --team-id <team ID>
set -e
cd "$(dirname "$0")"

# Why this version can't be published, empty when it can
commit=$(git rev-parse HEAD)
problem=
if [ "$(git branch --show-current)" != main ]; then problem="this is not the main branch"
elif [ -n "$(git status --porcelain)" ]; then problem="there are changes that are not committed"
elif ! gh auth status >/dev/null 2>&1; then problem="not logged in to GitHub, run: gh auth login"
elif ! git fetch -q --tags origin main; then problem="GitHub can't be reached"
elif [ "$commit" != "$(git rev-parse origin/main)" ]; then problem="main is not the same as on GitHub, pull or push first"
elif [ -n "$(git tag --points-at HEAD)" ]; then problem="this commit is already released as $(git tag --points-at HEAD)"
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Only a note: a new dovi_tool has to be checked before it is included
dovi_note() {
    included=$(sed -n 's/^dovi_version=//p' build.sh)
    if ! curl -fsSL --max-time 20 -o "$work/dovi.json" https://api.github.com/repos/quietvoid/dovi_tool/releases/latest 2>/dev/null ||
        ! latest=$(plutil -extract tag_name raw -o - "$work/dovi.json" 2>/dev/null); then
        echo "Could not check for a new dovi_tool. This release includes $included."
    elif [ "$latest" != "$included" ] && [ "$(printf '%s\n' "$included" "$latest" | sort -V | tail -1)" = "$latest" ]; then
        echo "dovi_tool $latest is available, this release includes $included. To update it, see \"Included dovi_tool\" in RUNBOOK.md."
    fi
}
dovi=$(dovi_note)
if [ -n "$dovi" ]; then echo "$dovi" >&2; fi

mkdir "$work/Remuse"
./build.sh --installer "$work/Remuse"
app=$work/Remuse/Remuse.app
dmg=build/Remuse.dmg
team=$(codesign -dvv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
if [ "$team" = "not set" ]; then
    echo "The app is only signed for this Mac. The installer needs the Developer ID certificate and profile." >&2
    exit 1
fi

mkdir -p build
# Builds from before January 2027 still have Finder's menu entries, which are only for the app in Applications
if plutil -extract NSServices xml1 -o /dev/null build/Remuse.app/Contents/Info.plist 2>/dev/null; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/build/Remuse.app" || true
    rm -rf build/Remuse.app
fi
ln -s /Applications "$work/Remuse/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname Remuse -srcfolder "$work/Remuse" -format UDZO -o "$dmg"
# The certificate the app was signed with
codesign -d --extract-certificates="$work/certificate" "$app" 2>/dev/null
codesign --timestamp --sign "$(shasum "$work/certificate0" | cut -d ' ' -f 1 | tr a-f A-F)" "$dmg"

if xcrun notarytool history --keychain-profile remuse >/dev/null 2>&1; then
    checked=yes
    echo "Waiting for Apple to check the disk image. This usually takes a few minutes."
    xcrun notarytool submit "$dmg" --keychain-profile remuse --wait --output-format plist > "$work/result.plist" || true
    status=$(plutil -extract status raw -o - "$work/result.plist" 2>/dev/null || echo "no answer")
    if [ "$status" != Accepted ]; then
        echo "Apple did not accept the disk image: $status" >&2
        if id=$(plutil -extract id raw -o - "$work/result.plist" 2>/dev/null); then xcrun notarytool log "$id" --keychain-profile remuse >&2; fi
        exit 1
    fi
    # Attaches the result, so the Mac doesn't have to ask Apple
    xcrun stapler staple -q "$dmg"
    spctl --assess --type open --context context:primary-signature "$dmg"
    echo "Built and checked by Apple: $PWD/$dmg"
else
    checked=
    echo "Built: $PWD/$dmg"
    echo "NOT checked by Apple, so other Macs may block it. To change that, save the login (or check the internet connection):" >&2
    echo "xcrun notarytool store-credentials remuse --team-id $team" >&2
fi

version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
case $version in
    *."$(git rev-parse --short=7 "$commit")") ;;
    *) problem=${problem:-"the code changed while building"} ;;
esac
# Again, because the first one is far up by now
if [ -n "$dovi" ]; then echo "$dovi" >&2; fi
if [ -n "$problem" ]; then
    echo "NOT published on GitHub: $problem." >&2
    exit 2
fi
{
    echo "Open Remuse.dmg and drag Remuse to Applications. Needs macOS 14 or later, Apple silicon or Intel, and ffmpeg (\`brew install ffmpeg\`)."
    if [ -z "$checked" ]; then
        echo
        echo "Apple has not checked this disk image. If macOS blocks the app, allow it in System Settings > Privacy & Security."
    fi
    if last=$(git describe --tags --abbrev=0 2>/dev/null); then
        echo
        echo "Changes since $last:"
        echo
        git log --reverse --format='- %s' "$last..$commit"
    fi
} > "$work/notes"
gh release create "$version" "$dmg" --target "$commit" --title "Remuse $version" --notes-file "$work/notes"
git fetch -q --tags origin

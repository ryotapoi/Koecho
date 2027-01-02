#!/bin/sh
set -eu

if [ -z "${1-}" ] || [ -n "${2-}" ]; then
    printf 'Usage: %s <version tag, such as v2.3.0>\n' "$0" >&2
    exit 2
fi
CDPATH= cd "$(dirname "$0")/.."
tag=$1
version=$(printf '%s' "$tag" | sed 's/^v//')
commit=$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}") || {
    printf 'No such tag: %s\n' "$tag" >&2
    exit 1
}
team=5AGP9L4RNN
release="$PWD/.tmp/release/$tag"
work="$release/work"
archive="$work/Koecho.xcarchive"
app="$work/notarized/Koecho.app"
zip="$release/Koecho-$version.zip"

if [ -e "$zip" ]; then
    printf 'Already notarized: %s\nDelete it to build and notarize again.\n' "$zip" >&2
    exit 1
fi
expected_xcode="Xcode $(git show "$commit:.xcode-version")"
actual_xcode=$(xcodebuild -version | head -n 1)
if [ "$actual_xcode" != "$expected_xcode" ]; then
    printf 'Expected %s, got %s. Select it with DEVELOPER_DIR=/Applications/<app-name>.app/Contents/Developer.\n' \
        "$expected_xcode" "$actual_xcode" >&2
    exit 1
fi

rm -rf "$work"
mkdir -p "$work/source"

run() {
    label=$1
    log="$work/$2.log"
    shift 2
    printf '%s...\n' "$label"
    "$@" > "$log" 2>&1 || {
        tail -n 30 "$log" >&2
        printf 'Failed. Full log: %s\n' "$log" >&2
        exit 1
    }
}

archive_property() {
    plutil -extract "ApplicationProperties.$1" raw -o - "$archive/Info.plist"
}

git archive --output="$work/source.tar" "$commit"
tar -xf "$work/source.tar" -C "$work/source"

run "Building $tag ($(git rev-parse --short "$commit"))" archive \
    xcodebuild archive -project "$work/source/Koecho.xcodeproj" -scheme Koecho \
    -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath "$work/derived" -archivePath "$archive"

built=$(archive_property CFBundleShortVersionString)
if [ "$built" != "$version" ]; then
    printf 'The app built from %s has version %s. Nothing was sent to Apple.\n' "$tag" "$built" >&2
    exit 1
fi

cat > "$work/upload.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>destination</key>
	<string>upload</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>$team</string>
</dict>
</plist>
PLIST
run 'Signing and uploading to the Apple notary service' upload \
    xcodebuild -exportArchive -archivePath "$archive" \
    -exportOptionsPlist "$work/upload.plist" -exportPath "$work/upload"

printf 'Waiting for the notary service (up to 30 minutes)...\n'
attempts=0
until xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$work/notarized" \
    > "$work/notarized.log" 2>&1; do
    attempts=$((attempts + 1))
    if [ "$attempts" -ge 60 ] || ! grep -q 'is processing and not ready' "$work/notarized.log"; then
        tail -n 30 "$work/notarized.log" >&2
        printf 'Could not get the notarized app. Full log: %s\n' "$work/notarized.log" >&2
        exit 1
    fi
    sleep 30
done

run 'Checking the signature' codesign codesign --verify --deep --strict --verbose=2 "$app"
run 'Checking the notarization ticket' stapler xcrun stapler validate "$app"
run 'Checking that Gatekeeper accepts the app' gatekeeper spctl --assess --type execute --verbose=2 "$app"

ditto -c -k --keepParent "$app" "$work/Koecho.zip"
mv "$work/Koecho.zip" "$zip"
printf 'Notarized %s (build %s, commit %s)\n%s\n' \
    "$tag" "$(archive_property CFBundleVersion)" "$commit" "$zip"
rm -rf "$work"

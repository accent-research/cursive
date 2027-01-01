#!/bin/sh
# Archives a Release build of Cursive for TestFlight and exports it for App Store Connect.
#   scripts/testflight.sh            archive and export (an .ipa in build/testflight/), no upload
#   scripts/testflight.sh --upload   archive and upload to App Store Connect
# Exports with the Apple Distribution certificate in the keychain and the App Store
# profiles "Cursive App Store", "Cursive Keyboard App Store", "Cursive Asset Downloader App Store",
# and "Cursive Clean Link App Store"
# (made with the API key; remake them when the certificate is renewed; on another Mac or the CI runner,
# install them with `scripts/asc.py profiles`), and uploads with the App Store Connect API
# key in scripts/appstoreconnect.env. The build number is
# the commit count, so every commit uploads with a higher one; the version is the project's
# MARKETING_VERSION. Build from a clean, pushed commit so a build maps to one commit.
# Needs the bundled data the build uses (gitignored, made by the fetch/build scripts):
# the dictionary, the n-gram table and the swipe encoder.
set -eu
# macOS's own tools first: Xcode's packaging calls /usr/bin/rsync, which starts whichever rsync is
# first on PATH, and Homebrew's 3.x doesn't take the options it passes ("Copy failed", 2026-11-14).
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH
cd "$(dirname "$0")/.."
upload=no
[ "${1:-}" = "--upload" ] && upload=yes

for file in CursiveKeyboard/Lexicon/en-US.lexicon CursiveKeyboard/Lexicon/en-US.ngram \
    CursiveKeyboard/SwipeModels/CursiveEncoder.mlpackage \
    CursiveKeyboard/SwipeModels/CursiveContext.mlpackage \
    CursiveKeyboard/SwipeModels/CursiveReranker.mlpackage; do
    [ -e "$file" ] || { echo "Missing $file (see CLAUDE.md: fetch/build scripts)"; exit 1; }
done
if [ -n "$(git status --porcelain)" ]; then
    echo "Uncommitted changes: commit first so the build matches a commit." >&2
    [ "$upload" = yes ] && exit 1
fi

# Sign and upload with the App Store Connect API key if it's set up (scripts/appstoreconnect.env,
# see the example file); otherwise with the Xcode account.
auth=""
if [ -f scripts/appstoreconnect.env ]; then
    . scripts/appstoreconnect.env
    auth="-authenticationKeyPath $ASC_KEY_PATH -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
fi

build=$(git rev-list --count HEAD)
commit=$(git rev-parse --short HEAD)
out=build/testflight
archive="$out/Cursive-$build.xcarchive"
mkdir -p "$out"
echo "Archiving build $build ($commit)..."
xcodebuild archive -scheme Cursive -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$archive" -derivedDataPath "$out/DerivedData" -allowProvisioningUpdates $auth \
    CURRENT_PROJECT_VERSION="$build" REGISTER_APP_GROUPS=NO -quiet

options="$out/ExportOptions.plist"
destination=export
[ "$upload" = yes ] && destination=upload
cat > "$options" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>$destination</string>
    <key>signingStyle</key><string>manual</string>
    <key>signingCertificate</key><string>Apple Distribution</string>
    <key>provisioningProfiles</key>
    <dict>
        <key>net.willis936.Cursive</key><string>Cursive App Store</string>
        <key>net.willis936.Cursive.CursiveKeyboard</key><string>Cursive Keyboard App Store</string>
        <key>net.willis936.Cursive.CursiveAssetDownloader</key><string>Cursive Asset Downloader App Store</string>
        <key>net.willis936.Cursive.CursiveCleanLink</key><string>Cursive Clean Link App Store</string>
    </dict>
    <key>teamID</key><string>NA7YBHWA2V</string>
    <key>manageAppVersionAndBuildNumber</key><false/>
    <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
    -exportPath "$out/export-$build" -allowProvisioningUpdates $auth
if [ "$upload" = yes ]; then
    echo "Uploaded build $build ($commit). It shows in App Store Connect → TestFlight after processing."
else
    echo "Exported: $out/export-$build (not uploaded; run with --upload to send it)."
fi

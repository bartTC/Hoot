# Hoot — build and release
# Usage: just <command>

default:
    @just --list

# Build build/Hoot.app locally. Add --quicklook to register its Finder preview.
[arg('quicklook', long, value='yes')]
build quicklook="no":
    ./build.sh
    @if [ "{{quicklook}}" = yes ]; then \
        /usr/bin/pluginkit -a "$PWD/build/Hoot.app/Contents/PlugIns/HootQuickLook.appex" && \
        echo "Registered Hoot Quick Look"; \
    fi

# Run the Hoot and Quick Look tests.
test:
    swift test

# Compile the Icon Composer document for macOS 26+ and macOS 15. Requires Xcode 26 or later.
icon:
    #!/bin/bash
    set -euo pipefail
    xcode="$(ls -d /Applications/Xcode*.app | tail -1)"
    out="$(mktemp -d)"
    DEVELOPER_DIR="$xcode/Contents/Developer" xcrun actool Resources/AppIcon.icon --compile "$out" \
        --app-icon AppIcon --enable-on-demand-resources NO --development-region en \
        --target-device mac --platform macosx --minimum-deployment-target 15.0 \
        --output-partial-info-plist "$out/partial.plist" --output-format human-readable-text
    # actool's fallback stops at 256 px. Render the full set up to 1024 px for macOS 15.
    iconutil -c icns "$out/Assets.car" -o "$out/FullSize.icns" AppIcon
    cp "$out/Assets.car" Resources/Assets.car
    cp "$out/FullSize.icns" Resources/AppIcon.icns
    rm -rf "$out"
    echo "Wrote Resources/Assets.car and Resources/AppIcon.icns"

# Store notarization credentials in the keychain (once)
notary-setup:
    xcrun notarytool store-credentials hoot

# Build, sign, notarize and zip the tagged commit
release tag:
    ./scripts/release.sh {{tag}}

# Create the GitHub release with the notarized zip
publish tag:
    gh release create {{tag}} "build/release/Hoot-$(echo {{tag}} | sed 's/^v//').zip" --title "Hoot {{tag}}" --generate-notes

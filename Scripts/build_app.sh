#!/bin/bash
#
# Construit ScanDuo.app et son image disque d'installation.
#
#   ./Scripts/build_app.sh
#
# Produit :
#   build/ScanDuo.app        l'application (Apple Silicon + Intel)
#   build/ScanDuo-<version>.dmg   l'image disque à ouvrir pour installer
#   build/ScanDuo-<version>.zip   la même application, en archive zip
#
# Prérequis : macOS 13 ou plus récent, avec Xcode ou les « Command Line Tools »
# (xcode-select --install). Aucun compte développeur Apple n'est nécessaire :
# l'application est signée localement (signature « ad hoc »).
#
# Variables facultatives :
#   SCANDUO_VERSION=1.1.0      numéro de version
#   SCANDUO_BUILD=1            numéro de construction
#   SCANDUO_NATIVE_ONLY=1      ne compile que pour le processeur de ce Mac (plus rapide)
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="${SCANDUO_VERSION:-1.1.0}"
BUILD_NUMBER="${SCANDUO_BUILD:-1}"
MIN_MACOS="13.0"
BUNDLE_ID="com.scanduo.app"

BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/ScanDuo.app"
CONTENTS="$APP/Contents"

step() { printf '\n==> %s\n' "$1"; }

if [ "$(uname -s)" != "Darwin" ]; then
    echo "Ce script doit être exécuté sur macOS." >&2
    exit 1
fi

rm -rf "$BUILD_DIR"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

# --- Application principale (SwiftUI) ---------------------------------------------------------

build_arch() {
    swift build -c release --arch "$1"
}

bin_path() {
    swift build -c release --arch "$1" --show-bin-path
}

NATIVE_ARCH="$(uname -m)"
if [ "${SCANDUO_NATIVE_ONLY:-0}" = "1" ]; then
    step "Compilation de l'application ($NATIVE_ARCH)"
    build_arch "$NATIVE_ARCH"
    cp "$(bin_path "$NATIVE_ARCH")/ScanDuo" "$CONTENTS/MacOS/ScanDuo"
else
    step "Compilation de l'application (Apple Silicon)"
    build_arch arm64
    step "Compilation de l'application (Intel)"
    build_arch x86_64
    step "Assemblage du binaire universel"
    lipo -create "$(bin_path arm64)/ScanDuo" "$(bin_path x86_64)/ScanDuo" -output "$CONTENTS/MacOS/ScanDuo"
fi
chmod 755 "$CONTENTS/MacOS/ScanDuo"

# --- Pont TWAIN (toujours Intel : le pilote Canon DRC225.ds est un binaire x86_64) --------------

step "Compilation du pont TWAIN (Intel x86_64)"
clang -arch x86_64 -mmacosx-version-min="$MIN_MACOS" \
    -fobjc-arc -O2 -Wall -Wno-deprecated-declarations \
    -framework Cocoa -framework ImageIO -framework CoreServices \
    "$ROOT/Helper/TwainBridge/TwainBridge.m" \
    -o "$CONTENTS/MacOS/TwainBridge"
chmod 755 "$CONTENTS/MacOS/TwainBridge"

# --- Écoute du bouton Start du scanner (USB, sans le pilote Canon : binaire universel) ----------

step "Compilation du module d'écoute du bouton Start"
clang -arch arm64 -arch x86_64 -mmacosx-version-min="$MIN_MACOS" \
    -O2 -Wall \
    -framework IOKit -framework CoreFoundation \
    "$ROOT/Helper/ScanDuoPanel/ScanDuoPanel.c" \
    -o "$CONTENTS/MacOS/ScanDuoPanel"
chmod 755 "$CONTENTS/MacOS/ScanDuoPanel"

# --- Icône -------------------------------------------------------------------------------------

step "Création de l'icône"
ICONSET="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    double=$((size * 2))
    sips -z "$size" "$size" "$ROOT/Resources/AppIcon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" "$ROOT/Resources/AppIcon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# --- Info.plist --------------------------------------------------------------------------------

step "Écriture de Info.plist"
sed -e "s/@VERSION@/$VERSION/g" \
    -e "s/@BUILD@/$BUILD_NUMBER/g" \
    -e "s/@BUNDLE_ID@/$BUNDLE_ID/g" \
    -e "s/@MIN_MACOS@/$MIN_MACOS/g" \
    "$ROOT/Resources/Info.plist.in" > "$CONTENTS/Info.plist"
plutil -lint "$CONTENTS/Info.plist"
printf 'APPL????' > "$CONTENTS/PkgInfo"

# --- Signature locale --------------------------------------------------------------------------
#
# Signature « ad hoc », sans environnement d'exécution renforcé ni bac à sable : le pont doit
# pouvoir charger le pilote Canon, qui est une extension tierce installée dans /Library.

step "Signature locale de l'application"
codesign --force --sign - "$CONTENTS/MacOS/TwainBridge"
codesign --force --sign - "$CONTENTS/MacOS/ScanDuoPanel"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

# --- Vérifications -----------------------------------------------------------------------------

step "Vérifications"
lipo -info "$CONTENTS/MacOS/ScanDuo"
lipo -info "$CONTENTS/MacOS/TwainBridge"
lipo -info "$CONTENTS/MacOS/ScanDuoPanel"
if ! lipo -archs "$CONTENTS/MacOS/TwainBridge" | grep -q "x86_64"; then
    echo "Le pont TWAIN doit être un binaire Intel (x86_64)." >&2
    exit 1
fi

# --- Image disque et archive -------------------------------------------------------------------

step "Création de l'image disque"
STAGING="$BUILD_DIR/dmg"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
cp "$ROOT/docs/INSTALLATION.md" "$STAGING/Lisez-moi.txt"
DMG="$BUILD_DIR/ScanDuo-$VERSION.dmg"
hdiutil create -volname "ScanDuo" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGING"

step "Création de l'archive zip"
ZIP="$BUILD_DIR/ScanDuo-$VERSION.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

printf '\nTerminé.\n  Application : %s\n  Image disque : %s\n  Archive : %s\n' "$APP" "$DMG" "$ZIP"

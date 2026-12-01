#!/bin/bash
# Compila las dos apps. Ejecutar en el Mac mini M4 (necesita las Command Line Tools o Xcode):
#
#   ./build.sh            → build/Monitor Emisor.app   (Apple Silicon, macOS 14+)
#                           build/Monitor Receptor.app (Intel + Apple Silicon, macOS 14+)
#                           build/Monitor Receptor.zip (para copiarlo al iMac)
set -euo pipefail
cd "$(dirname "$0")"

BUILD=build
SDK="$(xcrun --sdk macosx --show-sdk-path)"
FLAGS=(-O -whole-module-optimization -swift-version 5 -sdk "$SDK")

rm -rf "$BUILD"
mkdir -p "$BUILD/tmp"

echo "▸ Compilando Monitor Emisor (arm64, macOS 14+)…"
SENDER="$BUILD/Monitor Emisor.app"
mkdir -p "$SENDER/Contents/MacOS"
xcrun swiftc "${FLAGS[@]}" -target arm64-apple-macos14.0 \
    -import-objc-header Sources/Sender/CGVirtualDisplay.h \
    Sources/Shared/*.swift Sources/Sender/*.swift \
    -framework CoreGraphics -framework ScreenCaptureKit -framework VideoToolbox \
    -o "$SENDER/Contents/MacOS/MonitorEmisor"
cp Resources/Sender-Info.plist "$SENDER/Contents/Info.plist"

echo "▸ Compilando Monitor Receptor (x86_64 + arm64, macOS 14+)…"
# Mínimo macOS 14: las Command Line Tools recientes ya no traen para Intel las bibliotecas de
# compatibilidad de Swift (libswiftCompatibility56/Packs) que exigen los destinos anteriores.
# -runtime-compatibility-version none evita además que se intenten enlazar.
RECEIVER="$BUILD/Monitor Receptor.app"
mkdir -p "$RECEIVER/Contents/MacOS"
for ARCH in x86_64 arm64; do
    xcrun swiftc "${FLAGS[@]}" -target "$ARCH-apple-macos14.0" -runtime-compatibility-version none \
        Sources/Shared/*.swift Sources/Receiver/*.swift \
        -framework AVFoundation -framework VideoToolbox \
        -o "$BUILD/tmp/MonitorReceptor-$ARCH"
done
lipo -create "$BUILD/tmp/MonitorReceptor-x86_64" "$BUILD/tmp/MonitorReceptor-arm64" \
     -output "$RECEIVER/Contents/MacOS/MonitorReceptor"
cp Resources/Receiver-Info.plist "$RECEIVER/Contents/Info.plist"
rm -rf "$BUILD/tmp"

echo "▸ Firmando (firma local ad-hoc)…"
codesign --force --sign - "$SENDER"
codesign --force --sign - "$RECEIVER"

echo "▸ Empaquetando el Receptor para el iMac…"
(cd "$BUILD" && ditto -c -k --keepParent "Monitor Receptor.app" "Monitor Receptor.zip")

echo
echo "Listo:"
echo "  $BUILD/Monitor Emisor.app    → arrástrala a /Aplicaciones del Mac mini"
echo "  $BUILD/Monitor Receptor.zip  → cópialo al iMac (AirDrop, USB o carpeta compartida)"

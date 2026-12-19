#!/bin/bash
# Baut "build/krnr Extensions.app": Swift-Host + Laufzeit + Node + esbuild.
# Signiert mit SIGN_IDENTITY (Developer ID für Releases), sonst Apple Development, sonst ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
# ARCH=universal (Standard, CI) | arm64 | x86_64 (Releases: je Architektur halb so groß)
ARCH="${ARCH:-universal}"
OUT="${OUT_DIR:-build}/krnr Extensions.app"

./scripts/fetch-node.sh
# Eigenes Node für den Bau der Laufzeit (kein Homebrew nötig)
export PATH="$PWD/work/toolchain/node/bin:$PATH"
[[ -f runtime/dist/runtime.js && "${REBUILD_RUNTIME:-0}" != "1" ]] || ./runtime/build.sh

ARCH_FLAGS=()
case "$ARCH" in
    universal) [[ "${UNIVERSAL:-1}" == "1" ]] && ARCH_FLAGS=(--arch arm64 --arch x86_64) ;;
    arm64|x86_64) ARCH_FLAGS=(--arch "$ARCH") ;;
    *) echo "ARCH unbekannt: $ARCH" >&2; exit 2 ;;
esac
swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)/KrnrExtensions"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources/runtime"
cp "$BIN" "$OUT/Contents/MacOS/KrnrExtensions"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" Resources/Info.plist > "$OUT/Contents/Info.plist"
cp runtime/dist/runtime.js "$OUT/Contents/Resources/runtime/runtime.js"
cp runtime/tools/build-extension.mjs "$OUT/Contents/Resources/runtime/build-extension.mjs"
cp work/toolchain/esbuild "$OUT/Contents/Resources/runtime/esbuild"
cp -R work/toolchain/node "$OUT/Contents/Resources/node"
cp LICENSE NOTICE.md "$OUT/Contents/Resources/"
# Nur was zur Laufzeit gebraucht wird
rm -rf "$OUT/Contents/Resources/node/lib/node_modules/corepack"
find "$OUT/Contents/Resources/node/lib/node_modules/npm" -type d \( -name docs -o -name man \) -prune -exec rm -rf {} +
# Einzel-Architektur: Node und esbuild ausdünnen
if [[ "$ARCH" == "arm64" || "$ARCH" == "x86_64" ]]; then
    for f in "$OUT/Contents/Resources/node/bin/node" "$OUT/Contents/Resources/runtime/esbuild"; do
        lipo -thin "$ARCH" "$f" -output "$f.thin" && mv "$f.thin" "$f"
    done
fi

IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}' || true)"
fi
SIGN_OPTS=(--force --options runtime)
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="-"
    echo "⚠️  Keine Signatur-Identität – ad hoc signiert."
elif [[ "$IDENTITY" == Developer\ ID* ]]; then
    SIGN_OPTS+=(--timestamp)
fi
sign() { codesign "${SIGN_OPTS[@]}" --sign "$IDENTITY" "$@"; }

# Von innen nach außen: native Hilfsprogramme in npm (falls vorhanden), esbuild, Node (JIT), App.
while IFS= read -r -d '' f; do
    if file "$f" | grep -q "Mach-O"; then sign "$f"; fi
done < <(find "$OUT/Contents/Resources/node/lib" -type f -perm -u+x -print0)
sign "$OUT/Contents/Resources/runtime/esbuild"
sign --entitlements Resources/Node.entitlements "$OUT/Contents/Resources/node/bin/node"
sign --entitlements Resources/App.entitlements "$OUT"
codesign --verify --deep --strict "$OUT"

du -sh "$OUT"
echo "✅ $OUT (Version $VERSION, Build $BUILD_NUMBER, signiert mit: $IDENTITY)"

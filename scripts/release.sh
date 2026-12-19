#!/bin/bash
# Release von krnr Extensions (nur auf dem Mac, nur auf ausdrückliche Bitte):
#   scripts/release.sh <version>
# Baut arm64 und x86_64 getrennt, signiert (Developer ID), notarisiert, heftet das Ticket an,
# veröffentlicht als Release "extensions-v<version>" in akrnr/krnr-dock und aktualisiert dort
# extensions.json (Versionsverzeichnis, das krnr Dock in Einstellungen › Plugins liest).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
VERSION="${1:?Version angeben, z. B. scripts/release.sh 0.1.0}"
RELEASES_REPO="${RELEASES_REPO:-akrnr/krnr-dock}"
NOTARY_PROFILE="${NOTARY_PROFILE:-krnr-notary}"
MIN_DOCK="${MIN_DOCK:-0.13.0}"
TAG="extensions-v$VERSION"
STAGE="$ROOT/work/release-$VERSION"
RELEASES_DIR="$ROOT/work/releases"
log() { echo "=== $(date +%H:%M:%S) $* ==="; }
die() { echo "✗ $*" >&2; exit 1; }

IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
[[ -n "$IDENTITY" ]] || die "Keine Developer-ID-Identität im Schlüsselbund"
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 || die "notarytool-Profil $NOTARY_PROFILE fehlt"
command -v gh >/dev/null || die "gh (GitHub CLI) fehlt"
gh release view "$TAG" -R "$RELEASES_REPO" >/dev/null 2>&1 && die "Release $TAG existiert schon – Version erhöhen."

rm -rf "$STAGE"; mkdir -p "$STAGE"
export PATH="$ROOT/work/toolchain/node/bin:$PATH"
REBUILD_RUNTIME=1 ./scripts/fetch-node.sh >/dev/null
./runtime/build.sh >/dev/null

for arch in arm64 x86_64; do
    log "Bauen $arch"
    ARCH="$arch" OUT_DIR="$STAGE/$arch" VERSION="$VERSION" SIGN_IDENTITY="$IDENTITY" ./scripts/build-app.sh | tail -2
    app="$STAGE/$arch/krnr Extensions.app"
    log "Notarisieren $arch"
    ditto -c -k --keepParent "$app" "$STAGE/notarize-$arch.zip"
    xcrun notarytool submit "$STAGE/notarize-$arch.zip" --keychain-profile "$NOTARY_PROFILE" --wait | tail -3
    xcrun stapler staple "$app"
    spctl -a -vv -t exec "$app" 2>&1 | tail -2
    zip="$STAGE/krnr-Extensions-$VERSION-$arch.zip"
    ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
    # bash 3.2 (macOS): keine assoziativen Arrays → Dateien
    shasum -a 256 "$zip" | awk '{print $1}' > "$STAGE/$arch.sha256"
    stat -f %z "$zip" > "$STAGE/$arch.size"
    log "PACKAGE OK $arch: $(du -h "$zip" | cut -f1)"
done

log "Veröffentlichen $TAG in $RELEASES_REPO"
if [[ ! -d "$RELEASES_DIR/.git" ]]; then
    gh repo clone "$RELEASES_REPO" "$RELEASES_DIR" -- -q
fi
git -C "$RELEASES_DIR" pull -q --ff-only
notes="$(python3 - "$ROOT/release/notes.json" "$VERSION" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    data = {}
for release in data.get("releases", []):
    if release.get("version") == sys.argv[2]:
        print("\n".join("- " + i for i in release.get("de", []) or release.get("en", [])))
PY
)"
[[ -n "$notes" ]] || notes="krnr Extensions $VERSION"
gh release create "$TAG" "$STAGE/krnr-Extensions-$VERSION-arm64.zip" "$STAGE/krnr-Extensions-$VERSION-x86_64.zip" \
    -R "$RELEASES_REPO" --target main --title "krnr Extensions $VERSION" --notes "$notes"
base="https://github.com/$RELEASES_REPO/releases/download/$TAG"
python3 - "$RELEASES_DIR/extensions.json" "$VERSION" "$MIN_DOCK" "$base" \
    "$(cat "$STAGE/arm64.sha256")" "$(cat "$STAGE/arm64.size")" "$(cat "$STAGE/x86_64.sha256")" "$(cat "$STAGE/x86_64.size")" <<'PY'
import json, sys
path, version, min_dock, base, sha_a, size_a, sha_x, size_x = sys.argv[1:]
json.dump({
    "version": version,
    "minDock": min_dock,
    "assets": {
        "arm64": {"url": f"{base}/krnr-Extensions-{version}-arm64.zip", "sha256": sha_a, "size": int(size_a)},
        "x86_64": {"url": f"{base}/krnr-Extensions-{version}-x86_64.zip", "sha256": sha_x, "size": int(size_x)},
    },
}, open(path, "w"), indent=2)
PY
(cd "$RELEASES_DIR" && git add extensions.json && git commit -qm "krnr Extensions $VERSION" && git push -q origin HEAD:main)
log "PUBLISH OK: $TAG – Verzeichnis: https://raw.githubusercontent.com/$RELEASES_REPO/main/extensions.json"

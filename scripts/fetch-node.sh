#!/bin/bash
# Lädt Node (LTS-Linie, Standard 22 wie Raycast) und esbuild für arm64 + x86_64,
# prüft die Prüfsummen und legt Universal-Binaries unter work/toolchain/ ab.
set -euo pipefail
cd "$(dirname "$0")/.."
NODE_MAJOR="${NODE_MAJOR:-22}"
OUT=work/toolchain
mkdir -p work "$OUT"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

NODE_VERSION="${NODE_VERSION:-$(curl -fsSL https://nodejs.org/dist/index.json | python3 -c "
import json,sys
print(next(r['version'] for r in json.load(sys.stdin) if r['version'].startswith('v${NODE_MAJOR}.') and r['lts']))")}"
echo "Node $NODE_VERSION"
if [[ -x "$OUT/node/bin/node" && "$(cat "$OUT/node.version" 2>/dev/null)" == "$NODE_VERSION" ]]; then
    echo "bereits vorhanden"
else
    curl -fsSL "https://nodejs.org/dist/$NODE_VERSION/SHASUMS256.txt" -o "$TMP/SHASUMS256.txt"
    for arch in arm64 x64; do
        file="node-$NODE_VERSION-darwin-$arch.tar.gz"
        curl -fsSL "https://nodejs.org/dist/$NODE_VERSION/$file" -o "$TMP/$file"
        (cd "$TMP" && grep " $file\$" SHASUMS256.txt | shasum -a 256 -c -)
        mkdir -p "$TMP/$arch" && tar -xzf "$TMP/$file" -C "$TMP/$arch" --strip-components 1
    done
    rm -rf "$OUT/node"
    mkdir -p "$OUT/node/bin" "$OUT/node/lib"
    lipo -create "$TMP/arm64/bin/node" "$TMP/x64/bin/node" -output "$OUT/node/bin/node"
    # npm/npx (relative Verweise auf lib/node_modules/npm) – auch für den Bau ohne Homebrew-Node
    cp -P "$TMP/arm64/bin/npm" "$TMP/arm64/bin/npx" "$OUT/node/bin/"
    # npm (reines JavaScript) für die Installation von Store-Erweiterungen
    cp -R "$TMP/arm64/lib/node_modules" "$OUT/node/lib/"
    cp "$TMP/arm64/LICENSE" "$OUT/node/LICENSE"
    echo "$NODE_VERSION" > "$OUT/node.version"
fi

ESBUILD_VERSION="${ESBUILD_VERSION:-$(node -p "require('./runtime/vendor/extension-manager/node_modules/esbuild/package.json').version" 2>/dev/null || echo 0.25.9)}"
echo "esbuild $ESBUILD_VERSION"
if [[ ! -x "$OUT/esbuild" || "$(cat "$OUT/esbuild.version" 2>/dev/null)" != "$ESBUILD_VERSION" ]]; then
    for arch in arm64 x64; do
        url="https://registry.npmjs.org/@esbuild/darwin-$arch/-/darwin-$arch-$ESBUILD_VERSION.tgz"
        curl -fsSL "$url" -o "$TMP/esbuild-$arch.tgz"
        expected="$(curl -fsSL "https://registry.npmjs.org/@esbuild/darwin-$arch/$ESBUILD_VERSION" | python3 -c "import json,sys; print(json.load(sys.stdin)['dist']['integrity'])")"
        actual="sha512-$(openssl dgst -sha512 -binary "$TMP/esbuild-$arch.tgz" | base64 | tr -d '\n')"
        [[ "$expected" == "$actual" ]] || { echo "esbuild $arch: Prüfsumme falsch"; exit 1; }
        mkdir -p "$TMP/esbuild-$arch" && tar -xzf "$TMP/esbuild-$arch.tgz" -C "$TMP/esbuild-$arch"
    done
    lipo -create "$TMP/esbuild-arm64/package/bin/esbuild" "$TMP/esbuild-x64/package/bin/esbuild" -output "$OUT/esbuild"
    echo "$ESBUILD_VERSION" > "$OUT/esbuild.version"
fi
ls -la "$OUT/node/bin/node" "$OUT/esbuild"

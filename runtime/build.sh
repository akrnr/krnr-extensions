#!/bin/bash
# Baut die Extension-Laufzeit (runtime.js) aus den übernommenen Vicinae-Paketen.
# Ergebnis: runtime/dist/runtime.js – wird von krnr Extensions mit dem gebündelten Node gestartet.
set -euo pipefail
cd "$(dirname "$0")"
FIG=fig
GEN="node tools/figgen.mjs"
V=vendor

echo "▶ Schnittstellen erzeugen (figgen)"
$GEN $FIG/tsapi.fig --client typescript --output $V/api/src/api/proto/api.ts
$GEN $FIG/manager.fig --server typescript --output $V/extension-manager/src/proto/manager.ts
$GEN $FIG/manager-extension.fig --client typescript --output $V/extension-manager/src/proto/manager-extension.ts
$GEN $FIG/manager-extension.fig --server typescript --output $V/extension-manager/src/proto/extension-manager.ts
$GEN $FIG/tsapi.fig --client typescript --output $V/extension-manager/src/proto/api.ts
$GEN $FIG/tsapi.fig --json --output dist/tsapi.json
$GEN $FIG/manager.fig --json --output dist/manager.json

echo "▶ Abhängigkeiten"
for p in api raycast-api-compat extension-manager; do
    (cd $V/$p && npm ci --no-audit --no-fund --loglevel=error)
done

echo "▶ Laufzeit bündeln"
(cd $V/extension-manager && node scripts/build.mjs)
mkdir -p dist
cp $V/extension-manager/dist/runtime.js dist/runtime.js
ls -la dist/runtime.js

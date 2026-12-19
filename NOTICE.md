# Herkunft / Attribution

krnr Extensions ist freie Software unter der **GNU General Public License v3.0** (siehe `LICENSE`).

## Vicinae

Die Extension-Laufzeit unter `runtime/vendor/` (Pakete `api`, `raycast-api-compat`,
`extension-manager`) sowie die Schnittstellenbeschreibungen unter `runtime/fig/` stammen aus
**Vicinae** – https://github.com/vicinaehq/vicinae – © die Vicinae-Autor:innen, GPL-3.0.
Übernommener Stand: siehe `runtime/vendor/VICINAE_REVISION`.

Änderungen gegenüber Vicinae werden in `runtime/vendor/CHANGES-krnr.md` festgehalten.

`runtime/tools/figgen.mjs` ist eine eigene Umsetzung des figura-Codegenerators (TypeScript-Ausgabe),
damit die Laufzeit ohne das C++-Werkzeug gebaut werden kann.

## Raycast

„Raycast“ ist eine Marke der Raycast Technologies Ltd. krnr Extensions ist ein unabhängiges Projekt
und lädt Raycast-Erweiterungen ausschließlich aus deren öffentlichem, MIT-lizenzierten Quellcode
(https://github.com/raycast/extensions) bzw. aus lokalen Ordnern.

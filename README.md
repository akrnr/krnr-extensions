# krnr Extensions

Optionale Begleit-App zu **krnr Dock**: führt Raycast-kompatible Erweiterungen aus und liefert
deren Oberfläche (Listen, Details, Aktionen) an die Suche von krnr Dock, die sie nativ anzeigt.

- Wird aus krnr Dock heraus installiert (Einstellungen › Plugins) – wer sie nicht will, lädt nie Node.
- Gebündeltes, signiertes Node – keine Homebrew-Abhängigkeit.
- Raycast-Erweiterungen aus lokalen Ordnern oder aus dem öffentlichen Quellcode (raycast/extensions).

## Aufbau

| Teil | Inhalt |
|---|---|
| `runtime/` | Extension-Laufzeit (TypeScript, aus Vicinae übernommen) → `runtime/dist/runtime.js` |
| `runtime/tools/figgen.mjs` | Codegenerator für die Schnittstellen (`runtime/fig/*.fig`) |
| `runtime/tools/test-host.mjs` | Test-Host: prüft das Protokoll ohne Mac |
| `Sources/KrnrExtensions` | Host-App (Swift): Node-Prozess, Erweiterungen, Brücke zu krnr Dock |

## Protokoll (Kurz)

Laufzeit ↔ Host: stdin/stdout, je Nachricht 4 Byte Länge (Big Endian) + JSON-RPC 2.0.
Methoden `Dienst/methode` laut `runtime/fig/manager.fig`; die Nachrichten der Erweiterung
(`runtime/fig/tsapi.fig`: `UI/render`, `Storage/*`, `Clipboard/*` …) kommen eingepackt als
`Manager/extensionMessage` und werden über `Manager/messageExtension` beantwortet.

Lizenz: GPL-3.0 – Herkunft siehe `NOTICE.md`.

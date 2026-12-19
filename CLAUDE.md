# krnr Extensions – Hinweise für Claude

- Begleit-App zu krnr Dock (Repo akrnr/dockfix): führt Raycast-kompatible Erweiterungen aus, krnr Dock zeigt die Oberfläche nativ.
- GPL-3.0. `runtime/vendor/` stammt aus Vicinae – Änderungen dort in `runtime/vendor/CHANGES-krnr.md` festhalten, Herkunft in `NOTICE.md`.
- Schnittstellen nur über `runtime/fig/*.fig` + `runtime/tools/figgen.mjs` erzeugen (kein figura/C++).
- Fremdcode (Vicinae, Raycast-Erweiterungen) nicht im Arbeitsbereich ausführen – Builds/Tests laufen in CI (macOS-Runner) bzw. auf dem Mac.
- Swift-Teil: Swift Package, Swift-5-Sprachmodus, macOS 14+, keine eigenen @MainActor-Klassen, Hops über DispatchQueue.main.async.
- UI-Texte zweisprachig über `loc("English", "Deutsch")`.
- Akku zuerst: Node-Prozess nur, solange eine Erweiterung läuft; keine Dauer-Timer.
- Releases nur nach ausdrücklicher Bitte des Users.

import AppKit

/// krnr Extensions – unsichtbare Begleit-App (LSUIElement). Bedient wird sie über krnr Dock
/// (Einstellungen › Plugins und die Suche); hier laufen Node-Laufzeit, Installation und Brücke.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let protocolVersion = 1

    let catalog = ExtensionCatalog()
    let preferences = PreferenceStore()
    lazy var sessions = SessionManager(catalog: catalog, preferences: preferences)
    lazy var installer = Installer(catalog: catalog)
    let bridge = DockBridge()

    func applicationDidFinishLaunching(_ notification: Notification) {
        catalog.reload()
        catalog.onChange = { [weak self] in self?.bridge.broadcast("catalogChanged") }
        installer.onProgress = { [weak self] target, message in
            self?.bridge.broadcast("installProgress", ["target": target, "message": message])
        }
        bridge.onRequest = { [weak self] connection, id, method, params in
            self?.handle(connection, id, method, params)
        }
        bridge.onDisconnect = { [weak self] connection in
            self?.sessions.closeAll(for: connection)
        }
        // Ruhe geben: bei Schlaf, Bildschirm aus und Sperre läuft keine Erweiterung weiter.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(rest), name: name, object: nil)
        }
        do {
            try bridge.start()
        } catch {
            Log.info("Brücke konnte nicht starten: \(error)")
        }
        Log.info("krnr Extensions \(Self.version) gestartet, \(catalog.extensions.count) Erweiterung(en)")
    }

    @objc private func rest() {
        sessions.rest()
    }

    func applicationWillTerminate(_ notification: Notification) {
        sessions.shutdown()
        unlink(Paths.bridgeSocket.path)
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    // MARK: - Anfragen von krnr Dock

    private func handle(_ c: BridgeConnection, _ id: Int, _ method: String, _ p: JSONObject) {
        func done(_ result: Result<JSONObject, Error>) {
            switch result {
            case .success(let value): c.reply(id, result: value)
            case .failure(let error): c.reply(id, error: error)
            }
        }
        let sessionID = p["session"] as? String ?? ""

        switch method {
        case "hello", "status":
            c.reply(id, result: [
                "version": Self.version, "protocol": Self.protocolVersion,
                "extensions": catalog.extensions.count,
                "runtimeRunning": sessions.isRuntimeRunning, "sessions": sessions.sessionCount,
            ])
        case "catalog":
            catalog.reload()
            c.reply(id, result: ["extensions": catalog.extensions.map(\.json)])
        case "launch":
            sessions.launch(commandID: p["command"] as? String ?? "", arguments: p["arguments"] as? JSONObject ?? [:],
                            client: c, completion: done)
        case "search":
            sessions.search(sessionID: sessionID, text: p["text"] as? String ?? "")
            c.reply(id, result: nil)
        case "select":
            sessions.select(sessionID: sessionID, itemID: p["item"] as? Int)
            c.reply(id, result: nil)
        case "action":
            sessions.action(sessionID: sessionID, handler: p["handler"] as? String ?? "", args: p["args"] as? [Any] ?? [])
            c.reply(id, result: nil)
        case "back":
            c.reply(id, result: ["closed": sessions.back(sessionID: sessionID)])
        case "close":
            sessions.close(sessionID: sessionID)
            c.reply(id, result: nil)

        case "preferences":
            guard let manifest = catalog.manifest(p["extension"] as? String ?? "") else {
                return c.reply(id, error: BridgeError("unknown extension"))
            }
            c.reply(id, result: ["extension": manifest.json, "values": preferences.publicValues(for: manifest)])
        case "setPreference":
            guard let manifest = catalog.manifest(p["extension"] as? String ?? ""), let name = p["name"] as? String else {
                return c.reply(id, error: BridgeError("unknown extension"))
            }
            preferences.set(manifest, name: name, value: p["value"] ?? "")
            c.reply(id, result: nil)

        case "installFolder":
            installer.installFolder(p["path"] as? String ?? "") { result in
                done(result.map { ["extension": $0] })
            }
        case "storeSearch":
            installer.storeSearch(p["query"] as? String ?? "") { result in
                done(result.map { ["results": $0] })
            }
        case "storeDetails":
            installer.storeDetails(p["slug"] as? String ?? "", completion: done)
        case "storeInstall":
            installer.storeInstall(p["slug"] as? String ?? "") { result in
                done(result.map { ["extension": $0] })
            }
        case "uninstall":
            let extensionID = p["extension"] as? String ?? ""
            do {
                try catalog.remove(extensionID)
                preferences.removeAll(for: extensionID)
                c.reply(id, result: nil)
            } catch {
                c.reply(id, error: error)
            }
        case "revealExtensions":
            NSWorkspace.shared.open(Paths.extensions)
            c.reply(id, result: nil)
        case "quit":
            c.reply(id, result: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
        default:
            c.reply(id, error: BridgeError("unknown method \(method)"))
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

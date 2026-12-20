import AppKit
import Foundation

/// Verwaltet die Laufzeit und die laufenden Befehle und beantwortet die API-Aufrufe
/// der Erweiterungen (runtime/fig/tsapi.fig).
final class SessionManager {
    let catalog: ExtensionCatalog
    let preferences: PreferenceStore
    let storage = ExtensionStorage()
    private let runtime = RuntimeProcess()
    private var sessions: [String: Session] = [:]
    private var idleStop: DispatchWorkItem?
    /// Laufzeit nach dem letzten Befehl noch kurz behalten (schneller Neustart), dann beenden.
    private static let idleSeconds: TimeInterval = 90

    init(catalog: ExtensionCatalog, preferences: PreferenceStore) {
        self.catalog = catalog
        self.preferences = preferences
        runtime.onEvent = { [weak self] method, params in self?.handleRuntimeEvent(method, params) }
        runtime.onExit = { [weak self] _ in self?.runtimeExited() }
    }

    var isRuntimeRunning: Bool { runtime.isRunning }
    var sessionCount: Int { sessions.count }

    // MARK: - Befehle starten/steuern (von krnr Dock)

    func launch(commandID: String, arguments: JSONObject, client: BridgeConnection,
                completion: @escaping (Result<JSONObject, Error>) -> Void) {
        guard let (manifest, command) = catalog.command(commandID) else {
            return completion(.failure(BridgeError(loc("Command not found", "Befehl nicht gefunden") + ": \(commandID)")))
        }
        guard command.mode != "menu-bar" else {
            return completion(.failure(BridgeError(loc("Menu bar commands are not supported", "Menüleisten-Befehle werden nicht unterstützt"))))
        }
        let missing = preferences.missingRequired(for: manifest, command: command)
        guard missing.isEmpty else {
            return completion(.failure(BridgeError(loc("Missing settings: ", "Fehlende Einstellungen: ") + missing.joined(separator: ", "),
                                                   code: "missingPreferences", extensionID: manifest.id)))
        }
        do {
            try runtime.start()
        } catch {
            return completion(.failure(error))
        }
        idleStop?.cancel()
        let mode: String = command.mode == "no-view" ? "NoView" : "View"
        let options: JSONObject = [
            "mode": mode,
            "env": "Production",
            "vicinae_path": Paths.runtimeData.path,
            "entrypoint": manifest.entrypoint(for: command).path,
            "is_raycast": true,
            "command_name": command.name,
            "extension_id": manifest.id,
            "extension_name": manifest.id,
            "owner_or_author_name": manifest.author,
            "arguments": arguments,
            "preferences": preferences.values(for: manifest, command: command),
            "launch_context": [String: Any](),
            "launch_type": "User",
            "capabilities": ["browserExtension": false, "windowManagement": false, "wallpaper": false, "fileSearch": false],
        ]
        runtime.request("Manager/load", ["opts": options]) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let value):
                guard let sessionID = (value as? JSONObject)?["session_id"] as? String else {
                    return completion(.failure(BridgeError("load: invalid response")))
                }
                let session = Session(id: sessionID, manifest: manifest, command: command)
                session.client = client
                self.sessions[sessionID] = session
                Log.info("Gestartet: \(commandID) (\(sessionID))")
                completion(.success(["session": sessionID, "mode": command.mode, "title": command.title,
                                     "extensionTitle": manifest.title]))
                // Erst jetzt "ready": so gehen keine frühen Nachrichten verloren.
                self.runtime.request("Manager/ready", ["session_id": sessionID]) { [weak self] result in
                    guard let self, command.mode == "no-view" else { return }
                    // No-View-Befehle sind fertig, sobald der Einstieg zurückkehrt.
                    if case .success(let value) = result, let error = (value as? JSONObject)?["error"] as? String {
                        self.send(session, "toast", ["style": "Error", "title": command.title, "message": error])
                    }
                    self.end(sessionID, reason: "finished")
                }
            }
        }
    }

    func search(sessionID: String, text: String) {
        guard let session = sessions[sessionID] else { return }
        session.searchText = text
        if let (_, props) = session.firstNode(ofType: ["list", "grid"]), let handler = props["onSearchTextChange"] as? String {
            activate(session, handler: handler, args: [text])
        }
    }

    /// Eintrag ausgewählt: dessen Aktionen laden (Deferred) und onSelectionChange melden.
    func select(sessionID: String, itemID: Int?) {
        guard let session = sessions[sessionID] else { return }
        var mount: [String] = []
        if let itemID, let deferred = session.deferredHandler(forItem: itemID) {
            if !deferred.mounted { mount.append(deferred.handler) }
            let previous = session.swapMountedDeferred(deferred.handler)
            let release = previous.map { [$0] } ?? []
            if !mount.isEmpty || !release.isEmpty {
                notifyExtension(session, "UI/deferredRequested", ["mount": mount, "release": release])
            }
        } else {
            // Aktionen der Ansicht selbst (Detail, leere Liste)
            let rootHandlers = session.rootDeferredHandlers()
            if !rootHandlers.isEmpty { notifyExtension(session, "UI/deferredRequested", ["mount": rootHandlers, "release": []]) }
        }
        if let (_, list) = session.firstNode(ofType: ["list", "grid"]), let handler = list["onSelectionChange"] as? String {
            let itemProps = itemID.flatMap { session.props($0) }
            activate(session, handler: handler, args: [itemProps?["id"] ?? NSNull()])
        }
    }

    func action(sessionID: String, handler: String, args: [Any]) {
        guard let session = sessions[sessionID] else { return }
        activate(session, handler: handler, args: args)
    }

    /// esc: eine Ansicht zurück; auf der ersten Ansicht den Befehl beenden.
    func back(sessionID: String) -> Bool {
        guard let session = sessions[sessionID] else { return true }
        if session.depth > 1 {
            notifyExtension(session, "UI/viewPoped", [:])
            return false
        }
        close(sessionID: sessionID)
        return true
    }

    func close(sessionID: String) {
        guard sessions[sessionID] != nil else { return }
        runtime.request("Manager/unload", ["session_id": sessionID])
        end(sessionID, reason: "closed")
    }

    func closeAll(for client: BridgeConnection) {
        for (id, session) in sessions where session.client === client { close(sessionID: id) }
    }

    func shutdown() {
        runtime.stop()
    }

    /// Mac schläft, Bildschirme aus oder Sitzung gesperrt: laufende Befehle beenden und Node
    /// sofort stoppen (nicht erst nach der Leerlaufzeit). Beim Aufwachen startet nichts von selbst –
    /// die Laufzeit kommt erst mit dem nächsten Befehl wieder.
    func rest() {
        idleStop?.cancel()
        for id in Array(sessions.keys) {
            runtime.request("Manager/unload", ["session_id": id])
            end(id, reason: "sleep")
        }
        idleStop?.cancel()
        if runtime.isRunning {
            Log.info("Ruhezustand – Laufzeit wird beendet")
            runtime.stop()
        }
    }

    // MARK: - Intern

    private func end(_ sessionID: String, reason: String) {
        guard let session = sessions.removeValue(forKey: sessionID) else { return }
        send(session, "sessionEnded", ["reason": reason])
        scheduleIdleStop()
    }

    private func scheduleIdleStop() {
        idleStop?.cancel()
        guard sessions.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.sessions.isEmpty else { return }
            Log.info("Leerlauf – Laufzeit wird beendet")
            self.runtime.stop()
        }
        idleStop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleSeconds, execute: work)
    }

    private func runtimeExited() {
        for (id, session) in sessions {
            send(session, "sessionEnded", ["reason": "crash", "message": loc("The extension runtime stopped.", "Die Extension-Laufzeit wurde beendet.")])
            sessions.removeValue(forKey: id)
        }
    }

    private func activate(_ session: Session, handler: String, args: [Any]) {
        notifyExtension(session, "EventCore/handlerActivated", ["id": handler, "args": args])
    }

    private func notifyExtension(_ session: Session, _ method: String, _ params: JSONObject) {
        let payload = JSON.string(["jsonrpc": "2.0", "method": method, "params": params])
        runtime.request("Manager/messageExtension", ["session_id": session.id, "payload": payload])
    }

    private func reply(_ session: Session, id: Any, result: Any? = nil, error: String? = nil) {
        var message: JSONObject = ["jsonrpc": "2.0", "id": id]
        if let error { message["error"] = error } else { message["result"] = result ?? NSNull() }
        runtime.request("Manager/messageExtension", ["session_id": session.id, "payload": JSON.string(message)])
    }

    private func send(_ session: Session, _ event: String, _ params: JSONObject) {
        var p = params
        p["session"] = session.id
        session.client?.sendEvent(event, p)
    }

    private func handleRuntimeEvent(_ method: String, _ params: JSONObject) {
        guard let sessionID = params["session_id"] as? String, let session = sessions[sessionID] else { return }
        switch method {
        case "Manager/extensionMessage":
            guard let payload = params["payload"] as? String, let message = JSON.parse(payload) as? JSONObject else { return }
            handleExtensionMessage(session, message)
        case "Manager/extensionCrash":
            let reason = params["reason"] as? String ?? ""
            Log.info("Absturz \(session.manifest.id)/\(session.command.name): \(reason)")
            send(session, "sessionEnded", ["reason": "crash", "message": reason])
            sessions.removeValue(forKey: sessionID)
            scheduleIdleStop()
        default:
            break
        }
    }

    // MARK: - API der Erweiterungen

    private func handleExtensionMessage(_ session: Session, _ message: JSONObject) {
        guard let method = message["method"] as? String, let id = message["id"] else { return }
        let p = message["params"] as? JSONObject ?? [:]
        let ext = session.manifest.id

        switch method {
        // UI
        case "UI/render":
            session.apply(batchJSON: p["json"] as? String ?? "{}")
            if let view = session.snapshot() {
                send(session, "view", ["depth": session.depth, "view": view, "searchText": session.searchText])
            }
            reply(session, id: id)
        case "UI/showToast", "UI/updateToast":
            send(session, "toast", ["id": p["id"] ?? "", "style": p["style"] ?? "Info", "title": p["title"] ?? "", "message": p["message"] ?? ""])
            reply(session, id: id)
        case "UI/hideToast":
            send(session, "hideToast", ["id": p["id"] ?? ""])
            reply(session, id: id)
        case "UI/showHud":
            send(session, "hud", ["text": p["text"] ?? ""])
            send(session, "closeWindow", [:])
            reply(session, id: id)
        case "UI/closeMainWindow":
            send(session, "closeWindow", [:])
            reply(session, id: id)
        case "UI/popToRoot":
            for _ in 1..<max(session.depth, 1) { notifyExtension(session, "UI/viewPoped", [:]) }
            reply(session, id: id)
        case "UI/pushView":
            reply(session, id: id)
        case "UI/popView":
            reply(session, id: id)
            notifyExtension(session, "UI/viewPoped", [:])
        case "UI/setSearchText":
            session.searchText = p["text"] as? String ?? ""
            send(session, "setSearchText", ["text": session.searchText])
            reply(session, id: id)
        case "UI/confirmAlert":
            let payload = p["payload"] as? JSONObject ?? [:]
            DispatchQueue.main.async { [weak self] in
                let confirmed = Self.confirm(payload)
                self?.reply(session, id: id, result: confirmed)
            }
        case "UI/getSelectedText":
            reply(session, id: id, error: "getSelectedText is not supported yet")
        case "UI/sendDesktopNotification":
            let data = p["data"] as? JSONObject ?? [:]
            send(session, "hud", ["text": [data["title"] as? String, data["body"] as? String].compactMap { $0 }.joined(separator: " – ")])
            reply(session, id: id)

        // LocalStorage
        case "Storage/get": reply(session, id: id, result: storage.get(ext, p["key"] as? String ?? ""))
        case "Storage/set": storage.set(ext, p["key"] as? String ?? "", p["value"] ?? NSNull()); reply(session, id: id)
        case "Storage/remove": storage.remove(ext, p["key"] as? String ?? ""); reply(session, id: id)
        case "Storage/clear": storage.clear(ext); reply(session, id: id)
        case "Storage/list": reply(session, id: id, result: storage.list(ext))

        // Zwischenablage
        case "Clipboard/copy":
            Self.writeClipboard(p["content"] as? JSONObject ?? [:], concealed: (p["options"] as? JSONObject)?["concealed"] as? Bool ?? false)
            reply(session, id: id)
        case "Clipboard/paste":
            Self.writeClipboard(p["content"] as? JSONObject ?? [:], concealed: false)
            send(session, "paste", [:])
            reply(session, id: id)
        case "Clipboard/clear":
            NSPasteboard.general.clearContents()
            reply(session, id: id)
        case "Clipboard/readContent":
            var content: JSONObject = [:]
            if let text = NSPasteboard.general.string(forType: .string) { content["text"] = text }
            if let html = NSPasteboard.general.string(forType: .html) { content["html"] = html }
            reply(session, id: id, result: content)

        // Programme
        case "Application/list":
            reply(session, id: id, result: Self.applications(for: p["target"] as? String))
        case "Application/open":
            Self.open(target: p["target"] as? String ?? "", appID: p["appId"] as? String)
            reply(session, id: id)
        case "Application/getDefault":
            if let target = p["target"] as? String, let url = Self.targetURL(target),
               let app = NSWorkspace.shared.urlForApplication(toOpen: url) {
                reply(session, id: id, result: Self.appInfo(app))
            } else {
                reply(session, id: id, error: "No default application")
            }
        case "Application/showInFileBrowser":
            let url = URL(fileURLWithPath: ((p["target"] as? String ?? "") as NSString).expandingTildeInPath)
            if p["select"] as? Bool ?? true { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { NSWorkspace.shared.open(url) }
            reply(session, id: id)
        case "Application/trash":
            for path in p["paths"] as? [String] ?? [] {
                try? FileManager.default.trashItem(at: URL(fileURLWithPath: (path as NSString).expandingTildeInPath), resultingItemURL: nil)
            }
            reply(session, id: id)
        case "Application/runInTerminal":
            reply(session, id: id, result: false)

        // Befehle
        case "Command/openExtensionPreferences", "Command/openCommandPreferences":
            send(session, "openPreferences", ["extension": ext])
            reply(session, id: id)
        case "Command/updateCommandMetadata":
            reply(session, id: id)

        default:
            reply(session, id: id, error: "'\(method)' is not supported by krnr Extensions")
        }
    }

    // MARK: - Hilfen

    private static func writeClipboard(_ content: JSONObject, concealed: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let urls = content["urls"] as? [String], !urls.isEmpty {
            pb.writeObjects(urls.compactMap { s -> NSURL? in
                if s.hasPrefix("/") || s.hasPrefix("~") { return URL(fileURLWithPath: (s as NSString).expandingTildeInPath) as NSURL }
                return URL(string: s) as NSURL?
            })
        }
        if let html = content["html"] as? String { pb.setString(html, forType: .html) }
        if let text = content["text"] as? String { pb.setString(text, forType: .string) }
        // Markierung nach nspasteboard.org: Zwischenablage-Verläufe (auch krnr Dock) zeichnen das nicht auf.
        if concealed { pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
    }

    private static func targetURL(_ target: String) -> URL? {
        if target.hasPrefix("/") || target.hasPrefix("~") { return URL(fileURLWithPath: (target as NSString).expandingTildeInPath) }
        return URL(string: target)
    }

    private static func open(target: String, appID: String?) {
        guard let url = targetURL(target) else { return }
        if let appID, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID)
            ?? (FileManager.default.fileExists(atPath: appID) ? URL(fileURLWithPath: appID) : nil) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private static func appInfo(_ url: URL) -> JSONObject {
        let bundle = Bundle(url: url)
        return [
            "id": bundle?.bundleIdentifier ?? url.path,
            "name": FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
            "path": url.path,
        ]
    }

    private static func applications(for target: String?) -> [JSONObject] {
        if let target, let url = targetURL(target) {
            return NSWorkspace.shared.urlsForApplications(toOpen: url).map(appInfo)
        }
        let fm = FileManager.default
        let roots = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        return roots.flatMap { root -> [JSONObject] in
            ((try? fm.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasSuffix(".app") }
                .map { appInfo(URL(fileURLWithPath: root).appendingPathComponent($0)) }
        }
    }

    private static func confirm(_ payload: JSONObject) -> Bool {
        let alert = NSAlert()
        alert.messageText = payload["title"] as? String ?? ""
        alert.informativeText = payload["description"] as? String ?? ""
        let primary = (payload["primaryAction"] as? JSONObject)?["title"] as? String ?? "OK"
        let dismiss = (payload["dismissAction"] as? JSONObject)?["title"] as? String ?? loc("Cancel", "Abbrechen")
        let primaryButton = alert.addButton(withTitle: primary)
        if (payload["primaryAction"] as? JSONObject)?["style"] as? String == "Destructive" { primaryButton.hasDestructiveAction = true }
        alert.addButton(withTitle: dismiss)
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}

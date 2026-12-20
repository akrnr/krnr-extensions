import AppKit
import Foundation

/// UI-Texte zweisprachig: Englisch ist Standard, Deutsch bei deutscher Systemsprache.
func loc(_ en: String, _ de: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("de") == true ? de : en
}

typealias JSONObject = [String: Any]

enum JSON {
    static func data(_ object: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])
    }

    static func string(_ object: Any) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]) {
            return String(decoding: data, as: UTF8.self)
        }
        return "null"
    }

    static func parse(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func parse(_ string: String) -> Any? {
        parse(Data(string.utf8))
    }
}

/// Ordner von krnr Extensions.
enum Paths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ensure(base.appendingPathComponent("krnr Extensions", isDirectory: true))
    }
    /// Installierte (gebaute) Erweiterungen: <name>/package.json + <befehl>.js
    static var extensions: URL { ensure(support.appendingPathComponent("extensions", isDirectory: true)) }
    /// Laufzeitdaten je Erweiterung (support_path der Raycast-API).
    /// Ordner mit Endung ".noindex" lässt Spotlight aus – sonst indiziert es tausende Dateien
    /// (node_modules, Caches) und spotlightknowledged/mds laufen lange mit hoher Last.
    static var runtimeData: URL { noIndex("runtime") }
    /// Quellcode aus dem Store (wird dort gebaut, enthält node_modules)
    static var sources: URL { noIndex("sources") }

    /// Ordner "<name>.noindex"; einen alten Ordner ohne Endung einmalig dorthin verschieben.
    private static func noIndex(_ name: String) -> URL {
        let target = support.appendingPathComponent("\(name).noindex", isDirectory: true)
        let legacy = support.appendingPathComponent(name, isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: target.path), fm.fileExists(atPath: legacy.path) {
            try? fm.moveItem(at: legacy, to: target)
        }
        return ensure(target)
    }
    static var storage: URL { ensure(support.appendingPathComponent("storage", isDirectory: true)) }
    static var logs: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return ensure(base.appendingPathComponent("Logs/krnr Extensions", isDirectory: true))
    }
    /// Socket für krnr Dock
    static var bridgeSocket: URL { support.appendingPathComponent("bridge.sock") }

    /// Mitgelieferte Laufzeit (Contents/Resources)
    static var resources: URL { Bundle.main.resourceURL ?? URL(fileURLWithPath: ".") }
    static var node: URL { resources.appendingPathComponent("node/bin/node") }
    static var npmCLI: URL { resources.appendingPathComponent("node/lib/node_modules/npm/bin/npm-cli.js") }
    static var runtimeJS: URL { resources.appendingPathComponent("runtime/runtime.js") }
    static var buildTool: URL { resources.appendingPathComponent("runtime/build-extension.mjs") }
    static var esbuild: URL { resources.appendingPathComponent("runtime/esbuild") }

    private static func ensure(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }
}

enum Log {
    private static let queue = DispatchQueue(label: "at.akrnr.extensions.log")
    private static let url = Paths.logs.appendingPathComponent("krnr-extensions.log")

    static func info(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        NSLog("[krnr Extensions] %@", message)
        queue.async {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

import Foundation

/// Eine installierte (gebaute) Erweiterung: package.json im Raycast-Format.
struct ExtensionManifest {
    struct Preference {
        let name: String
        let type: String          // textfield, password, checkbox, dropdown, appPicker, file, directory
        let title: String
        let description: String
        let required: Bool
        let defaultValue: Any?
        let label: String?        // checkbox
        let options: [(title: String, value: String)] // dropdown

        init(_ raw: JSONObject) {
            name = raw["name"] as? String ?? ""
            type = raw["type"] as? String ?? "textfield"
            title = raw["title"] as? String ?? raw["label"] as? String ?? name
            description = raw["description"] as? String ?? ""
            required = raw["required"] as? Bool ?? false
            defaultValue = raw["default"]
            label = raw["label"] as? String
            options = (raw["data"] as? [JSONObject] ?? []).map { ($0["title"] as? String ?? "", $0["value"] as? String ?? "") }
        }

        var json: JSONObject {
            var object: JSONObject = ["name": name, "type": type, "title": title, "description": description, "required": required]
            if let defaultValue { object["default"] = defaultValue }
            if let label { object["label"] = label }
            if !options.isEmpty { object["data"] = options.map { ["title": $0.title, "value": $0.value] } }
            return object
        }
    }

    struct Command {
        let name: String
        let title: String
        let subtitle: String
        let description: String
        let mode: String          // view, no-view, menu-bar
        let icon: String?
        let keywords: [String]
        let arguments: [JSONObject]
        let preferences: [Preference]
    }

    let id: String                // Ordnername = package.json name
    let directory: URL
    let title: String
    let description: String
    let author: String
    let icon: String?
    let version: String?
    let commands: [Command]
    let preferences: [Preference]
    let raw: JSONObject

    init?(directory: URL) {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("package.json")),
              let raw = JSON.parse(data) as? JSONObject,
              let name = raw["name"] as? String else { return nil }
        self.raw = raw
        self.directory = directory
        id = name
        title = raw["title"] as? String ?? name
        description = raw["description"] as? String ?? ""
        author = raw["owner"] as? String ?? raw["author"] as? String ?? ""
        icon = raw["icon"] as? String
        version = raw["version"] as? String
        preferences = (raw["preferences"] as? [JSONObject] ?? []).map(Preference.init)
        commands = (raw["commands"] as? [JSONObject] ?? []).compactMap { c in
            guard let name = c["name"] as? String else { return nil }
            return Command(
                name: name,
                title: c["title"] as? String ?? name,
                subtitle: c["subtitle"] as? String ?? "",
                description: c["description"] as? String ?? "",
                mode: c["mode"] as? String ?? "view",
                icon: c["icon"] as? String,
                keywords: c["keywords"] as? [String] ?? [],
                arguments: c["arguments"] as? [JSONObject] ?? [],
                preferences: (c["preferences"] as? [JSONObject] ?? []).map(Preference.init)
            )
        }
    }

    func entrypoint(for command: Command) -> URL {
        directory.appendingPathComponent("\(command.name).js")
    }

    func iconPath(_ name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let url = directory.appendingPathComponent("assets").appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
    }

    /// Für krnr Dock (Liste in den Einstellungen und Befehle in der Suche).
    var json: JSONObject {
        [
            "id": id, "title": title, "description": description, "author": author,
            "version": version ?? "", "icon": iconPath(icon) ?? "",
            "preferences": preferences.map(\.json),
            "commands": commands.filter { $0.mode != "menu-bar" }.map { c in
                [
                    "id": "\(id)/\(c.name)", "name": c.name, "title": c.title, "subtitle": c.subtitle,
                    "description": c.description, "mode": c.mode, "keywords": c.keywords,
                    "icon": iconPath(c.icon) ?? iconPath(icon) ?? "",
                    "arguments": c.arguments, "preferences": c.preferences.map(\.json),
                    "available": FileManager.default.fileExists(atPath: entrypoint(for: c).path),
                ] as JSONObject
            },
            "unsupportedCommands": commands.filter { $0.mode == "menu-bar" }.map(\.title),
        ]
    }
}

/// Alle installierten Erweiterungen (Ordner unter Paths.extensions).
final class ExtensionCatalog {
    private(set) var extensions: [ExtensionManifest] = []
    /// Nur bei echter Änderung (sonst Schleife: krnr Dock lädt bei jeder Meldung neu).
    var onChange: (() -> Void)?
    private var fingerprint = ""

    func reload() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Paths.extensions, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        extensions = dirs.compactMap(ExtensionManifest.init(directory:)).sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        // Fingerabdruck: Ordner + Änderungszeit von package.json und Befehlsdateien
        let current = extensions.map { manifest -> String in
            let files = ["package.json"] + manifest.commands.map { "\($0.name).js" }
            let stamps = files.map { name -> String in
                let path = manifest.directory.appendingPathComponent(name).path
                let date = (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? nil
                return "\(name)@\(date?.timeIntervalSince1970 ?? 0)"
            }
            return manifest.id + ":" + stamps.joined(separator: ",")
        }.joined(separator: "|")
        guard current != fingerprint else { return }
        fingerprint = current
        onChange?()
    }

    func manifest(_ id: String) -> ExtensionManifest? {
        extensions.first { $0.id == id }
    }

    /// "erweiterung/befehl"
    func command(_ commandID: String) -> (ExtensionManifest, ExtensionManifest.Command)? {
        let parts = commandID.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let manifest = manifest(parts[0]),
              let command = manifest.commands.first(where: { $0.name == parts[1] }) else { return nil }
        return (manifest, command)
    }

    func remove(_ id: String) throws {
        guard let manifest = manifest(id) else { return }
        // In den Papierkorb statt endgültig löschen.
        try FileManager.default.trashItem(at: manifest.directory, resultingItemURL: nil)
        reload()
    }
}

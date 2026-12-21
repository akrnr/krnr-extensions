import Foundation
import Security

/// Einstellungen der Erweiterungen. Passwörter (type "password") im Schlüsselbund,
/// alles andere als JSON in Application Support.
final class PreferenceStore {
    private let url = Paths.support.appendingPathComponent("preferences.json")
    private var values: [String: JSONObject] = [:]   // extensionID -> name -> Wert
    private static let keychainService = "at.akrnr.extensions.preferences"

    init() {
        guard let data = try? Data(contentsOf: url) else { return }
        if let object = JSON.parse(data) as? [String: JSONObject] {
            values = object
        } else {
            // Nicht lesbar: sichern statt beim nächsten Speichern überschreiben.
            let backup = url.deletingLastPathComponent().appendingPathComponent("preferences-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: backup)
            Log.info("preferences.json nicht lesbar – gesichert als \(backup.lastPathComponent)")
        }
    }

    /// Werte für einen Befehl: Erweiterungs- und Befehls-Einstellungen, mit Vorgaben.
    func values(for manifest: ExtensionManifest, command: ExtensionManifest.Command?) -> JSONObject {
        var result: JSONObject = [:]
        let prefs = manifest.preferences + (command?.preferences ?? [])
        for pref in prefs {
            if pref.type == "password" {
                result[pref.name] = secret(manifest.id, pref.name) ?? (pref.defaultValue ?? "")
            } else if let stored = values[manifest.id]?[pref.name] {
                result[pref.name] = stored
            } else if let def = pref.defaultValue {
                result[pref.name] = def
            } else {
                result[pref.name] = pref.type == "checkbox" ? false : ""
            }
        }
        return result
    }

    /// Für die Einstellungsseite in krnr Dock: Passwörter nur als "gesetzt", nie im Klartext.
    func publicValues(for manifest: ExtensionManifest) -> JSONObject {
        var result: JSONObject = [:]
        let prefs = manifest.preferences + manifest.commands.flatMap(\.preferences)
        for pref in prefs {
            if pref.type == "password" {
                result[pref.name] = ["isSet": secret(manifest.id, pref.name)?.isEmpty == false]
            } else {
                result[pref.name] = values[manifest.id]?[pref.name] ?? pref.defaultValue ?? (pref.type == "checkbox" ? false : "")
            }
        }
        return result
    }

    func missingRequired(for manifest: ExtensionManifest, command: ExtensionManifest.Command) -> [String] {
        let current = values(for: manifest, command: command)
        return (manifest.preferences + command.preferences).filter { pref in
            guard pref.required else { return false }
            let value = current[pref.name]
            if let string = value as? String { return string.isEmpty }
            return value == nil
        }.map(\.title)
    }

    func set(_ manifest: ExtensionManifest, name: String, value: Any) {
        let prefs = manifest.preferences + manifest.commands.flatMap(\.preferences)
        if prefs.first(where: { $0.name == name })?.type == "password" {
            setSecret(manifest.id, name, value as? String ?? "")
        } else {
            var ext = values[manifest.id] ?? [:]
            ext[name] = value
            values[manifest.id] = ext
            save()
        }
    }

    func removeAll(for extensionID: String) {
        values.removeValue(forKey: extensionID)
        save()
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: Self.keychainService,
                                    kSecAttrLabel as String: "krnr Extensions – \(extensionID)"]
        SecItemDelete(query as CFDictionary)
    }

    private func save() {
        guard let data = JSON.data(values) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: - Schlüsselbund

    private func account(_ extensionID: String, _ name: String) -> String { "\(extensionID)/\(name)" }

    private func secret(_ extensionID: String, _ name: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account(extensionID, name),
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func setSecret(_ extensionID: String, _ name: String, _ value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account(extensionID, name),
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrLabel as String] = "krnr Extensions – \(extensionID)"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// LocalStorage der Erweiterungen (je Erweiterung eine JSON-Datei).
final class ExtensionStorage {
    private var cache: [String: JSONObject] = [:]

    private func url(_ extensionID: String) -> URL {
        Paths.storage.appendingPathComponent("\(extensionID).json")
    }

    private func load(_ extensionID: String) -> JSONObject {
        if let cached = cache[extensionID] { return cached }
        let file = url(extensionID)
        var object: JSONObject = [:]
        if let data = try? Data(contentsOf: file) {
            if let parsed = JSON.parse(data) as? JSONObject {
                object = parsed
            } else {
                let backup = file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: file, to: backup)
                Log.info("LocalStorage \(extensionID) nicht lesbar – gesichert")
            }
        }
        cache[extensionID] = object
        return object
    }

    private func save(_ extensionID: String, _ object: JSONObject) {
        cache[extensionID] = object
        guard let data = JSON.data(object) else { return }
        try? data.write(to: url(extensionID), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(extensionID).path)
    }

    func get(_ extensionID: String, _ key: String) -> Any { load(extensionID)[key] ?? NSNull() }
    func list(_ extensionID: String) -> JSONObject { load(extensionID) }
    func set(_ extensionID: String, _ key: String, _ value: Any) {
        var object = load(extensionID)
        object[key] = value
        save(extensionID, object)
    }
    func remove(_ extensionID: String, _ key: String) {
        var object = load(extensionID)
        object.removeValue(forKey: key)
        save(extensionID, object)
    }
    func clear(_ extensionID: String) { save(extensionID, [:]) }
}

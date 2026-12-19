import Foundation

/// Installiert Erweiterungen: aus einem lokalen Ordner (gebaut oder Quellcode) oder aus dem
/// öffentlichen Quellcode des Raycast-Stores (github.com/raycast/extensions, MIT).
/// Gebaut wird mit dem mitgelieferten Node + esbuild (runtime/build-extension.mjs).
/// npm läuft mit --ignore-scripts: keine Installationsskripte fremder Pakete.
final class Installer {
    private let catalog: ExtensionCatalog
    private let queue = DispatchQueue(label: "at.akrnr.extensions.installer", qos: .userInitiated)
    var onProgress: ((String, String) -> Void)?   // (Ziel, Meldung) – Hauptthread

    init(catalog: ExtensionCatalog) {
        self.catalog = catalog
    }

    // MARK: - Lokaler Ordner

    func installFolder(_ path: String, completion: @escaping (Result<String, Error>) -> Void) {
        let source = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result { try self.installFolderSync(source, label: source.lastPathComponent) }
            DispatchQueue.main.async {
                self.catalog.reload()
                completion(result)
            }
        }
    }

    private func installFolderSync(_ source: URL, label: String) throws -> String {
        let fm = FileManager.default
        guard let manifest = ExtensionManifest(directory: source) else {
            throw BridgeError(loc("No package.json with \"name\" and \"commands\" found", "Keine package.json mit \"name\" und \"commands\" gefunden"))
        }
        let target = Paths.extensions.appendingPathComponent(manifest.id, isDirectory: true)
        let alreadyBuilt = manifest.commands.allSatisfy { fm.fileExists(atPath: manifest.entrypoint(for: $0).path) }
        if alreadyBuilt {
            progress(label, loc("Copying …", "Kopiere …"))
            if source.standardizedFileURL != target.standardizedFileURL {
                try? fm.removeItem(at: target)
                try fm.copyItem(at: source, to: target)
            }
        } else {
            guard fm.fileExists(atPath: source.appendingPathComponent("src").path) else {
                throw BridgeError(loc("Neither built files nor a src/ folder found", "Weder gebaute Dateien noch ein src/-Ordner gefunden"))
            }
            if !fm.fileExists(atPath: source.appendingPathComponent("node_modules").path) {
                progress(label, loc("Installing dependencies …", "Installiere Abhängigkeiten …"))
                try npmInstall(in: source)
            }
            progress(label, loc("Building …", "Baue …"))
            try run(Paths.node, [Paths.buildTool.path, source.path, "--out", target.path, "--esbuild", Paths.esbuild.path], in: source)
        }
        progress(label, loc("Installed", "Installiert"))
        Log.info("Installiert: \(manifest.id) aus \(source.path)")
        return manifest.id
    }

    // MARK: - Raycast-Store (öffentlicher Quellcode)

    struct StoreEntry {
        let slug: String
        let treeSHA: String
    }

    private var storeIndex: [StoreEntry] = []
    private var storeIndexDate: Date?
    private static let api = "https://api.github.com/repos/raycast/extensions"
    private static let raw = "https://raw.githubusercontent.com/raycast/extensions"

    /// Sucht Erweiterungen nach Namen (Ordnernamen im Repo, ein Aufruf pro Tag gecacht).
    func storeSearch(_ query: String, completion: @escaping (Result<[JSONObject], Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result { () -> [JSONObject] in
                try self.loadStoreIndex()
                let q = query.lowercased().trimmingCharacters(in: .whitespaces)
                let words = q.split(separator: " ").map(String.init)
                let matches = self.storeIndex.filter { entry in words.allSatisfy { entry.slug.contains($0) } }
                    .sorted { a, b in
                        let ap = a.slug.hasPrefix(q), bp = b.slug.hasPrefix(q)
                        return ap != bp ? ap : a.slug < b.slug
                    }
                return matches.prefix(40).map { ["slug": $0.slug, "installed": self.catalogContains($0.slug)] }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Titel, Beschreibung, Befehle einer Store-Erweiterung (package.json aus dem Repo).
    func storeDetails(_ slug: String, completion: @escaping (Result<JSONObject, Error>) -> Void) {
        queue.async {
            let result = Result { () -> JSONObject in
                let data = try Self.fetch("\(Self.raw)/main/extensions/\(slug)/package.json")
                guard let object = JSON.parse(data) as? JSONObject else { throw BridgeError("package.json invalid") }
                return [
                    "slug": slug, "title": object["title"] ?? slug, "description": object["description"] ?? "",
                    "author": object["author"] ?? "", "license": object["license"] ?? "",
                    "commands": (object["commands"] as? [JSONObject] ?? []).map { ["title": $0["title"] ?? "", "mode": $0["mode"] ?? "view"] },
                ]
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func storeInstall(_ slug: String, completion: @escaping (Result<String, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result { () -> String in
                try self.loadStoreIndex()
                guard let entry = self.storeIndex.first(where: { $0.slug == slug }) else {
                    throw BridgeError(loc("Not found in the Raycast store", "Im Raycast-Store nicht gefunden") + ": \(slug)")
                }
                self.progress(slug, loc("Downloading source …", "Lade Quellcode …"))
                let source = Paths.sources.appendingPathComponent(slug, isDirectory: true)
                try? FileManager.default.removeItem(at: source)
                try self.downloadTree(entry, to: source)
                return try self.installFolderSync(source, label: slug)
            }
            DispatchQueue.main.async {
                self.catalog.reload()
                completion(result)
            }
        }
    }

    private func catalogContains(_ slug: String) -> Bool {
        FileManager.default.fileExists(atPath: Paths.sources.appendingPathComponent(slug).path)
    }

    private func loadStoreIndex() throws {
        if let date = storeIndexDate, Date().timeIntervalSince(date) < 86_400, !storeIndex.isEmpty { return }
        let cacheURL = Paths.support.appendingPathComponent("store-index.json")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
           let modified = attrs[.modificationDate] as? Date, Date().timeIntervalSince(modified) < 86_400,
           let data = try? Data(contentsOf: cacheURL), let list = JSON.parse(data) as? [[String]] {
            storeIndex = list.compactMap { $0.count == 2 ? StoreEntry(slug: $0[0], treeSHA: $0[1]) : nil }
            storeIndexDate = modified
            if !storeIndex.isEmpty { return }
        }
        // Wurzel → Ordner "extensions" → dessen Einträge (je ein Ordner pro Erweiterung)
        guard let root = JSON.parse(try Self.fetch("\(Self.api)/git/trees/main")) as? JSONObject,
              let extensionsSHA = (root["tree"] as? [JSONObject])?.first(where: { $0["path"] as? String == "extensions" })?["sha"] as? String,
              let tree = JSON.parse(try Self.fetch("\(Self.api)/git/trees/\(extensionsSHA)")) as? JSONObject,
              let entries = tree["tree"] as? [JSONObject] else {
            throw BridgeError(loc("Could not load the store index", "Store-Verzeichnis konnte nicht geladen werden"))
        }
        storeIndex = entries.compactMap { e in
            guard e["type"] as? String == "tree", let path = e["path"] as? String, let sha = e["sha"] as? String else { return nil }
            return StoreEntry(slug: path, treeSHA: sha)
        }
        storeIndexDate = Date()
        if let data = JSON.data(storeIndex.map { [$0.slug, $0.treeSHA] }) { try? data.write(to: cacheURL, options: .atomic) }
    }

    private func downloadTree(_ entry: StoreEntry, to target: URL) throws {
        guard let tree = JSON.parse(try Self.fetch("\(Self.api)/git/trees/\(entry.treeSHA)?recursive=1")) as? JSONObject,
              let files = tree["tree"] as? [JSONObject] else { throw BridgeError("tree invalid") }
        // Bilder für den Store (metadata/, media/) braucht es nicht.
        let wanted = files.filter { f in
            guard f["type"] as? String == "blob", let path = f["path"] as? String else { return false }
            return !path.hasPrefix("metadata/") && !path.hasPrefix("media/") && !path.hasPrefix(".")
        }
        guard wanted.count < 2000 else { throw BridgeError("extension too large") }
        for (index, file) in wanted.enumerated() {
            guard let path = file["path"] as? String, !path.contains("..") else { continue }
            let encoded = path.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
            let data = try Self.fetch("\(Self.raw)/main/extensions/\(entry.slug)/\(encoded)")
            let url = target.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            if index % 10 == 0 { progress(entry.slug, loc("Downloading", "Lade") + " \(index + 1)/\(wanted.count) …") }
        }
    }

    // MARK: - Hilfen

    private func npmInstall(in directory: URL) throws {
        let hasLock = FileManager.default.fileExists(atPath: directory.appendingPathComponent("package-lock.json").path)
        try run(Paths.node, [Paths.npmCLI.path, hasLock ? "ci" : "install", "--ignore-scripts", "--no-audit", "--no-fund",
                             "--loglevel=error", "--omit=dev"], in: directory)
    }

    private func run(_ executable: URL, _ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = [executable.deletingLastPathComponent().path, "/usr/bin", "/bin"].joined(separator: ":")
        env["npm_config_update_notifier"] = "false"
        process.environment = env
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        if !text.isEmpty { Log.info("\(executable.lastPathComponent) \(arguments.first ?? ""): \(text.suffix(2000))") }
        guard process.terminationStatus == 0 else {
            let lastLines = text.split(separator: "\n").suffix(6).joined(separator: "\n")
            throw BridgeError(lastLines.isEmpty ? "exit \(process.terminationStatus)" : lastLines)
        }
    }

    private func progress(_ target: String, _ message: String) {
        DispatchQueue.main.async { self.onProgress?(target, message) }
    }

    private static func fetch(_ urlString: String) throws -> Data {
        guard let url = URL(string: urlString) else { throw BridgeError("bad url") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("krnr-extensions", forHTTPHeaderField: "User-Agent")
        if urlString.hasPrefix("https://api.github.com") { request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept") }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(BridgeError("timeout"))
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { result = .failure(error) }
            else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                result = .failure(BridgeError("HTTP \(http.statusCode) – \(urlString)" + (http.statusCode == 403 ? " (GitHub rate limit?)" : "")))
            } else { result = .success(data ?? Data()) }
            semaphore.signal()
        }.resume()
        semaphore.wait()
        return try result.get()
    }
}

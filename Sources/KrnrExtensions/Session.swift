import Foundation

/// Ein laufender Befehl einer Erweiterung mit seinem Render-Baum.
///
/// Die Laufzeit schickt den Baum inkrementell (UI/render: geänderte Knoten, Kinderlisten,
/// entfernte Knoten, Ansichten-Stapel). Hier wird er nachgehalten; krnr Dock bekommt nach
/// jeder Änderung einen vollständigen Schnappschuss der obersten Ansicht (Listen sind klein).
final class Session {
    let id: String
    let manifest: ExtensionManifest
    let command: ExtensionManifest.Command
    /// Verbindung von krnr Dock, die den Befehl gestartet hat.
    weak var client: BridgeConnection?

    private var nodes: [Int: JSONObject] = [:]
    private var children: [Int: [Int]] = [:]
    private(set) var viewRoots: [Int] = []
    /// onMount-Handler des gerade geladenen Aktions-Panels (Deferred).
    private var mountedDeferred: String?
    var searchText = ""

    init(id: String, manifest: ExtensionManifest, command: ExtensionManifest.Command) {
        self.id = id
        self.manifest = manifest
        self.command = command
    }

    // MARK: - Render-Baum

    func apply(batchJSON: String) {
        guard let batch = JSON.parse(batchJSON) as? JSONObject else { return }
        for id in batch["removed"] as? [Int] ?? [] {
            removeSubtree(id)
        }
        for entry in batch["nodes"] as? [[Any]] ?? [] {
            guard entry.count == 2, let id = entry[0] as? Int, let props = entry[1] as? JSONObject else { continue }
            nodes[id] = props
        }
        for entry in batch["children"] as? [[Any]] ?? [] {
            guard entry.count == 2, let id = entry[0] as? Int, let kids = entry[1] as? [Int] else { continue }
            children[id] = kids
        }
        if let views = batch["views"] as? [JSONObject] {
            viewRoots = views.compactMap { $0["root"] as? Int }
        }
    }

    private func removeSubtree(_ id: Int) {
        for child in children[id] ?? [] { removeSubtree(child) }
        nodes.removeValue(forKey: id)
        children.removeValue(forKey: id)
    }

    var depth: Int { viewRoots.count }

    /// Oberste Ansicht als verschachteltes JSON: {"id","type","props","children"}.
    /// "view"- und "deferred"-Knoten werden aufgelöst (krnr Dock sieht nur Inhalte).
    func snapshot() -> JSONObject? {
        guard let root = viewRoots.last else { return nil }
        let content = flatten(root)
        return content.first
    }

    private func flatten(_ id: Int) -> [JSONObject] {
        guard var props = nodes[id] else { return [] }
        let type = props.removeValue(forKey: "$t") as? String ?? "unknown"
        let kids = (children[id] ?? []).flatMap(flatten)
        if type == "view" || type == "deferred" || type == "#text" {
            return kids
        }
        return [["id": id, "type": type, "props": props, "children": kids]]
    }

    // MARK: - Abfragen auf dem Baum

    private var topNodes: [Int] {
        guard let root = viewRoots.last else { return [] }
        var result: [Int] = []
        func walk(_ id: Int) {
            result.append(id)
            for child in children[id] ?? [] { walk(child) }
        }
        walk(root)
        return result
    }

    /// Erster Knoten eines Typs in der obersten Ansicht (list, detail, grid, form …).
    func firstNode(ofType types: Set<String>) -> (Int, JSONObject)? {
        for id in topNodes {
            if let props = nodes[id], let type = props["$t"] as? String, types.contains(type) { return (id, props) }
        }
        return nil
    }

    func props(_ id: Int) -> JSONObject? { nodes[id] }

    /// onMount des Deferred-Kindes eines Eintrags (Aktions-Panel), falls noch nicht geladen.
    func deferredHandler(forItem itemID: Int) -> (handler: String, mounted: Bool)? {
        for child in children[itemID] ?? [] {
            guard let props = nodes[child], props["$t"] as? String == "deferred", let handler = props["onMount"] as? String else { continue }
            return (handler, props["mounted"] as? Bool ?? false)
        }
        return nil
    }

    /// Aktions-Panel der Ansicht selbst (z. B. bei Detail oder leerer Liste).
    func rootDeferredHandlers() -> [String] {
        guard let root = viewRoots.last else { return [] }
        var result: [String] = []
        func walk(_ id: Int) {
            guard let props = nodes[id] else { return }
            let type = props["$t"] as? String
            if type == "list-item" || type == "grid-item" { return }
            if type == "deferred", let handler = props["onMount"] as? String, !(props["mounted"] as? Bool ?? false) {
                result.append(handler)
            }
            for child in children[id] ?? [] { walk(child) }
        }
        walk(root)
        return result
    }

    /// Merkt sich das geladene Aktions-Panel; liefert das vorherige zum Freigeben.
    func swapMountedDeferred(_ handler: String?) -> String? {
        let previous = mountedDeferred
        mountedDeferred = handler
        return previous == handler ? nil : previous
    }
}

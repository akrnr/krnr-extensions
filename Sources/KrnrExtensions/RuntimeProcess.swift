import Foundation

/// Der Node-Prozess mit der Extension-Laufzeit (runtime.js).
///
/// Protokoll: stdin/stdout, je Nachricht 4 Byte Länge (Big Endian) + JSON-RPC 2.0
/// (Methoden "Manager/…", siehe runtime/fig/manager.fig). Läuft nur, solange
/// Erweiterungen geladen sind – der SessionManager beendet ihn nach Leerlauf.
final class RuntimeProcess {
    typealias Completion = (Result<Any?, RuntimeError>) -> Void

    struct RuntimeError: Error, CustomStringConvertible {
        let description: String
    }

    /// Ereignisse der Laufzeit (Hauptthread): Methode, Parameter.
    var onEvent: ((String, JSONObject) -> Void)?
    /// Prozess beendet (Hauptthread).
    var onExit: ((Int32) -> Void)?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var buffer = Data()
    private var nextID = 1
    private var pending: [Int: Completion] = [:]
    private let writeQueue = DispatchQueue(label: "at.akrnr.extensions.runtime-write")

    var isRunning: Bool { process?.isRunning == true }

    func start() throws {
        guard !isRunning else { return }
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: Paths.node.path) else {
            throw RuntimeError(description: loc("Bundled Node is missing", "Mitgeliefertes Node fehlt") + " (\(Paths.node.path))")
        }
        guard fm.fileExists(atPath: Paths.runtimeJS.path) else {
            throw RuntimeError(description: loc("Extension runtime is missing", "Extension-Laufzeit fehlt"))
        }
        let process = Process()
        process.executableURL = Paths.node
        process.arguments = ["--max-old-space-size=1024", Paths.runtimeJS.path]
        process.currentDirectoryURL = Paths.runtimeData
        var env = ProcessInfo.processInfo.environment
        // Node und npm der App zuerst (Erweiterungen, die Unterprozesse starten)
        let nodeBin = Paths.node.deletingLastPathComponent().path
        env["PATH"] = [nodeBin, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        env.removeValue(forKey: "NODE_OPTIONS")
        process.environment = env

        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { Log.info("runtime: \(text)") }
        }
        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self else { return }
                Log.info("Laufzeit beendet (Status \(proc.terminationStatus))")
                let waiting = self.pending
                self.pending = [:]
                waiting.values.forEach { $0(.failure(RuntimeError(description: "runtime exited"))) }
                self.process = nil
                self.stdinHandle = nil
                self.buffer = Data()
                self.onExit?(proc.terminationStatus)
            }
        }
        try process.run()
        self.process = process
        stdinHandle = input.fileHandleForWriting
        Log.info("Laufzeit gestartet (PID \(process.processIdentifier))")
    }

    func stop() {
        guard let process, process.isRunning else { return }
        try? stdinHandle?.close()
        process.terminate()
    }

    // MARK: - JSON-RPC

    func request(_ method: String, _ params: JSONObject, completion: Completion? = nil) {
        let id = nextID
        nextID += 1
        if let completion { pending[id] = completion }
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    private func send(_ message: JSONObject) {
        guard let body = JSON.data(message), let handle = stdinHandle else { return }
        var length = UInt32(body.count).bigEndian
        var packet = Data(bytes: &length, count: 4)
        packet.append(body)
        writeQueue.async {
            do { try handle.write(contentsOf: packet) } catch { Log.info("Schreiben an Laufzeit fehlgeschlagen: \(error)") }
        }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while buffer.count >= 4 {
            let length = buffer.prefix(4).withUnsafeBytes { raw in
                raw.loadUnaligned(as: UInt32.self).bigEndian
            }
            guard buffer.count - 4 >= Int(length) else { return }
            let body = buffer.subdata(in: buffer.startIndex + 4 ..< buffer.startIndex + 4 + Int(length))
            buffer.removeSubrange(buffer.startIndex ..< buffer.startIndex + 4 + Int(length))
            guard let message = JSON.parse(body) as? JSONObject else { continue }
            dispatch(message)
        }
    }

    private func dispatch(_ message: JSONObject) {
        if let id = message["id"] as? Int, message["method"] == nil {
            guard let completion = pending.removeValue(forKey: id) else { return }
            if let error = message["error"], !(error is NSNull) {
                completion(.failure(RuntimeError(description: "\(error)")))
            } else {
                completion(.success(message["result"]))
            }
        } else if let method = message["method"] as? String {
            onEvent?(method, message["params"] as? JSONObject ?? [:])
        }
    }
}

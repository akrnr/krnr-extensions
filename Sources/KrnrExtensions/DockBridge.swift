import Darwin
import Foundation
import Security

struct BridgeError: Error, CustomStringConvertible {
    let description: String
    var code: String?
    var extensionID: String?
    init(_ description: String, code: String? = nil, extensionID: String? = nil) {
        self.description = description
        self.code = code
        self.extensionID = extensionID
    }
}

/// Eine Verbindung von krnr Dock (zeilenweise JSON).
/// Anfragen: {"id":1,"method":"…","params":{…}} → {"id":1,"result":…} | {"id":1,"error":"…"}
/// Ereignisse an krnr Dock: {"event":"view","params":{…}}
final class BridgeConnection {
    let fd: Int32
    private let readSource: DispatchSourceRead
    private let writeQueue = DispatchQueue(label: "at.akrnr.extensions.bridge-write")
    private var buffer = Data()
    var onRequest: ((BridgeConnection, Int, String, JSONObject) -> Void)?
    var onClose: ((BridgeConnection) -> Void)?
    private var closed = false

    init(fd: Int32) {
        self.fd = fd
        readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        readSource.setEventHandler { [weak self] in self?.readAvailable() }
        readSource.setCancelHandler { close(fd) }
        readSource.resume()
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let count = read(fd, &chunk, chunk.count)
        if count <= 0 { shutdown(); return }
        buffer.append(contentsOf: chunk[0..<count])
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty, let message = JSON.parse(line) as? JSONObject,
                  let id = message["id"] as? Int, let method = message["method"] as? String else { continue }
            onRequest?(self, id, method, message["params"] as? JSONObject ?? [:])
        }
    }

    func reply(_ id: Int, result: Any?) {
        write(["id": id, "result": result ?? NSNull()])
    }

    func reply(_ id: Int, error: Error) {
        var message: JSONObject = ["id": id, "error": "\(error)"]
        if let bridgeError = error as? BridgeError {
            if let code = bridgeError.code { message["code"] = code }
            if let ext = bridgeError.extensionID { message["extension"] = ext }
        }
        write(message)
    }

    func sendEvent(_ event: String, _ params: JSONObject) {
        write(["event": event, "params": params])
    }

    private func write(_ message: JSONObject) {
        guard !closed, var data = JSON.data(message) else { return }
        data.append(0x0A)
        let fd = self.fd
        writeQueue.async {
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if written <= 0 { if errno == EINTR { continue }; return }
                    offset += written
                }
            }
        }
    }

    func shutdown() {
        guard !closed else { return }
        closed = true
        readSource.cancel()
        onClose?(self)
    }
}

/// Unix-Socket-Server für krnr Dock (~/Library/Application Support/krnr Extensions/bridge.sock).
final class DockBridge {
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private(set) var connections: [BridgeConnection] = []
    var onRequest: ((BridgeConnection, Int, String, JSONObject) -> Void)?
    var onDisconnect: ((BridgeConnection) -> Void)?

    func start() throws {
        let path = Paths.bridgeSocket.path
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeError("socket() failed: \(errno)") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLength = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < maxLength else { close(fd); throw BridgeError("socket path too long") }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLength) { strncpy($0, path, maxLength - 1) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
        guard bound == 0 else { close(fd); throw BridgeError("bind() failed: \(errno)") }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else { close(fd); throw BridgeError("listen() failed: \(errno)") }
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.accept() }
        source.resume()
        acceptSource = source
        Log.info("Brücke bereit: \(path)")
    }

    private func accept() {
        let client = Darwin.accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        guard Self.peerIsTrusted(client) else {
            Log.info("Verbindung abgelehnt (nicht krnr Dock mit gleicher Signatur)")
            close(client)
            return
        }
        let connection = BridgeConnection(fd: client)
        connection.onRequest = { [weak self] conn, id, method, params in self?.onRequest?(conn, id, method, params) }
        connection.onClose = { [weak self] conn in
            self?.connections.removeAll { $0 === conn }
            self?.onDisconnect?(conn)
        }
        connections.append(connection)
    }

    func broadcast(_ event: String, _ params: JSONObject = [:]) {
        connections.forEach { $0.sendEvent(event, params) }
    }

    /// Nur krnr Dock mit derselben Team-ID darf sich verbinden. Ist krnr Extensions selbst
    /// nicht (oder nur ad hoc) signiert – Entwicklungs-Builds –, genügt derselbe Benutzer
    /// (der Socket ist ohnehin nur für ihn lesbar).
    private static func peerIsTrusted(_ fd: Int32) -> Bool {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else { return false }
        guard let ownTeam = teamID(of: nil) else { return true }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        let requirementText = "anchor apple generic and certificate leaf[subject.OU] = \"\(ownTeam)\" and identifier \"at.akrnr.dock\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// Team-ID des eigenen Codes (nil = unsigniert/ad hoc).
    private static func teamID(of code: SecCode?) -> String? {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

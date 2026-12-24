import Foundation
import Network

// Loopback-only authenticated datagrams. The App Group stores session ID, port,
// start time and sanitized terminal status only (never PCM or API credentials).
struct BroadcastConfig: Codable, Equatable {
    static let group = "group.com.yanbinzou.livetranslator"
    static let extensionPoint = "com.apple.broadcast-services-upload"
    static let sampleBufferMode = "RPBroadcastProcessModeSampleBuffer"
    let token: String
    let port: UInt16
    var createdAt = Date()

    // Both the host and its .broadcast extension derive the same candidate list.
    // This handles signers which use group.<renamed host ID>; it cannot grant
    // missing entitlements or infer arbitrary groups. The system decides access.
    static func groupCandidates(identifier: String?) -> [String] {
        guard var identifier = identifier, !identifier.isEmpty else { return [group] }
        if identifier.hasSuffix(".broadcast") { identifier.removeLast(".broadcast".count) }
        let inferred = "group." + identifier
        return inferred == group ? [group] : [group, inferred]
    }
    private static var container: URL? {
        for id in groupCandidates(identifier: Bundle.main.bundleIdentifier) {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
                return url
            }
        }
        return nil
    }
    static var file: URL? { container?.appendingPathComponent("active-broadcast.json") }
    private static var statusFile: URL? { container?.appendingPathComponent("broadcast-status.json") }

    static func validExtension(identifier: String?, hostIdentifier: String?, extensionInfo: [String: Any]?) -> Bool {
        guard let hostIdentifier = hostIdentifier,
              identifier == hostIdentifier + ".broadcast",
              let info = extensionInfo else { return false }
        return info["NSExtensionPointIdentifier"] as? String == extensionPoint
            && info["RPBroadcastProcessMode"] as? String == sampleBufferMode
    }
    // Call this on the containing app BEFORE any remote session is opened.
    // Only the host's signed group access can be verified at this point; actual
    // extension group access must be proven by its subsequent authenticated start.
    static func preflight(bundle: Bundle = .main) throws {
        guard let plugins = bundle.builtInPlugInsURL,
              let entries = try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil),
              entries.contains(where: { url in
                  guard url.pathExtension == "appex", let ext = Bundle(url: url) else { return false }
                  return validExtension(identifier: ext.bundleIdentifier, hostIdentifier: bundle.bundleIdentifier,
                                        extensionInfo: ext.infoDictionary?["NSExtension"] as? [String: Any])
              }) else { throw BroadcastError.extensionMissing }
        guard let container = container else { throw BroadcastError.group }
        let probe = container.appendingPathComponent(".broadcast-check-" + UUID().uuidString)
        let bytes = Data([0x4c, 0x54])
        defer { try? FileManager.default.removeItem(at: probe) }
        do {
            try bytes.write(to: probe, options: [.atomic])
            guard try Data(contentsOf: probe) == bytes else { throw BroadcastError.groupWrite }
        } catch { throw BroadcastError.groupWrite }
    }
    var valid: Bool { UUID(uuidString: token) != nil && port != 0 }
    func fresh(now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return valid && age >= -5 && age <= 120
    }
    static func read() -> Self? {
        guard let url = file, let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(Self.self, from: data), config.valid else { return nil }
        return config
    }
    func write() throws {
        guard let url = Self.file else { throw BroadcastError.group }
        guard valid else { throw BroadcastError.listener }
        do {
            try JSONEncoder().encode(self).write(to: url, options: [.atomic,.completeFileProtectionUntilFirstUserAuthentication])
            guard Self.read() == self else { throw BroadcastError.groupWrite }
        } catch { throw BroadcastError.groupWrite }
    }
    static func clear() { if let url = file { try? FileManager.default.removeItem(at: url) } }
    func clearIfCurrent() {
        if Self.read() == self { Self.clear() }
        if Self.readStatus()?.token == token, let url = Self.statusFile { try? FileManager.default.removeItem(at: url) }
    }
    func publishTerminal(_ failure: BroadcastError? = nil) {
        guard Self.read() == self, let url = Self.statusFile else { return }
        let status = BroadcastPeerStatus(token: token, failure: failure)
        if let data = try? JSONEncoder().encode(status) { try? data.write(to: url, options: [.atomic,.completeFileProtectionUntilFirstUserAuthentication]) }
    }
    static func readStatus() -> BroadcastPeerStatus? {
        guard let url = statusFile, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BroadcastPeerStatus.self, from: data)
    }
}
struct BroadcastPeerStatus: Codable {
    let token: String
    let failure: BroadcastError?
}
enum BroadcastError: String, Codable, LocalizedError {
    case extensionMissing, group, groupWrite, listener, listenerTimeout, peerTimeout, inactive
    var errorDescription: String? {
        switch self {
        case .extensionMissing: return "安装包的系统广播扩展缺失或标识不匹配（签名时必须保留 .broadcast 扩展）"
        case .group: return "当前签名没有可访问的 App Group；请为主应用和广播扩展签入同一个有效 App Group"
        case .groupWrite: return "App Group 容器无法写入，请检查签名及设备解锁状态"
        case .listener: return "本机广播接收器启动失败或连接中断"
        case .listenerTimeout: return "本机广播接收器在等待就绪时超时"
        case .peerTimeout: return "系统广播扩展未能连接本机接收器；请检查扩展签名、广播权限并重试"
        case .inactive: return "请先打开 Live Translator 并启动系统音频翻译，再从广播菜单选择本应用"
        }
    }
}
// Shared factory keeps the actual loopback transport independently testable on
// an unsigned iOS simulator without requiring ReplayKit or an App Group.
enum BroadcastTransport {
    static func makeListener() throws -> NWListener {
        let params = NWParameters.udp
        params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        params.requiredInterfaceType = .loopback
        return try NWListener(using:params,on:.any)
    }
    static func makePeer(port: NWEndpoint.Port) -> NWConnection {
        let params = NWParameters.udp
        params.requiredInterfaceType = .loopback
        return NWConnection(host:"127.0.0.1",port:port,using:params)
    }
}
enum CapturePacket {
    static let start: UInt8 = 0, pcm: UInt8 = 1, finish: UInt8 = 2, heartbeat: UInt8 = 3
    static func encode(token: String, kind: UInt8, sequence: UInt32, data: Data = Data()) -> Data {
        var result = Data(token.utf8)
        result.append(kind)
        var n = sequence.bigEndian
        withUnsafeBytes(of: &n) { result.append(contentsOf: $0) }
        result.append(data)
        return result
    }
    static func decode(_ packet: Data, token: String) -> (kind: UInt8, sequence: UInt32, data: Data)? {
        let prefix = Data(token.utf8)
        guard prefix.count == 36, packet.count >= 41, packet.prefix(36) == prefix else { return nil }
        let kind = packet[packet.startIndex + 36]
        let seq = packet.dropFirst(37).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let body = Data(packet.dropFirst(41))
        guard (kind == pcm && body.count == 3200) ||
              ([start,finish,heartbeat].contains(kind) && body.isEmpty) else { return nil }
        return (kind,seq,body)
    }
}
final class BroadcastReceiver {
    struct Snapshot {
        let started: Bool
        let ended: Bool
        let lastPacket: Date?
        let received: Int
        let lost: Int
        let dropped: Int
        let failure: String?
    }
    private let lock = NSLock()
    private let queue = DispatchQueue(label:"live-translator.broadcast.receiver")
    // Listener, callback, peers and timer are exclusively owned by queue.
    private var listener: NWListener?
    private var startup: ((Result<Void,Error>) -> Void)?
    private var connections: [NWConnection] = []
    private var statusTimer: DispatchSourceTimer?
    private var config: BroadcastConfig?
    private var request: UUID?
    private var alive = false
    private var started = false, ended = false
    private var failure: BroadcastError?
    private var lastPacket: Date?
    private var seq: UInt32?
    private var received = 0, lost = 0, dropped = 0
    private var pending: [Data] = []
    private func current(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return request == id
    }
    func start(completion: @escaping (Result<Void,Error>) -> Void) {
        let id = UUID()
        lock.lock()
        request = id; alive = false; started = false; ended = false; failure = nil
        lastPacket = nil; seq = nil; received = 0; lost = 0; dropped = 0; pending.removeAll()
        lock.unlock()
        queue.async {
            self.closeOnQueue()
            guard self.current(id) else { completion(.failure(CancellationError())); return }
            guard BroadcastConfig.file != nil else { completion(.failure(BroadcastError.group)); return }
            self.startup = completion
            do {
                let listener = try BroadcastTransport.makeListener()
                self.listener = listener
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self = self, let listener = listener,
                          self.listener === listener, self.current(id) else { return }
                    switch state {
                    case .ready:
                        guard self.startup != nil else { return }
                        guard let port = listener.port?.rawValue, port > 0 else {
                            self.failOnQueue(.listener, id:id); return
                        }
                        let c = BroadcastConfig(token:UUID().uuidString,port:port)
                        do {
                            try c.write()
                            self.lock.lock()
                            guard self.request == id else {
                                self.lock.unlock(); c.clearIfCurrent(); self.closeOnQueue(); return
                            }
                            self.config = c; self.alive = true
                            self.lock.unlock()
                            self.watchPeerStatus(id:id,config:c)
                            self.resolve(.success(()))
                        } catch {
                            self.failOnQueue((error as? BroadcastError) ?? .groupWrite, id:id)
                        }
                    case .failed, .cancelled:
                        self.failOnQueue(.listener, id:id)
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self, weak listener] c in
                    guard let self = self, let listener = listener, self.listener === listener,
                          self.current(id), self.connections.count < 4 else { c.cancel(); return }
                    self.connections.append(c)
                    c.start(queue:self.queue)
                    self.read(c,id:id)
                }
                listener.start(queue:self.queue)
                self.queue.asyncAfter(deadline:.now()+8) { [weak self,weak listener] in
                    guard let self = self, let listener = listener,
                          self.listener === listener, self.current(id), self.startup != nil else { return }
                    self.failOnQueue(.listenerTimeout,id:id)
                }
            } catch { self.failOnQueue(.listener,id:id) }
        }
    }
    private func watchPeerStatus(id:UUID,config c:BroadcastConfig) {
        let timer = DispatchSource.makeTimerSource(queue:queue)
        statusTimer = timer
        timer.schedule(deadline:.now()+0.5,repeating:0.5)
        timer.setEventHandler { [weak self] in
            guard let self = self, self.current(id),
                  let status = BroadcastConfig.readStatus(), status.token == c.token else { return }
            if let issue = status.failure { self.failOnQueue(issue,id:id) }
            else {
                self.lock.lock()
                if self.request == id { self.ended = true; self.alive = false }
                self.lock.unlock()
                self.closeOnQueue(keepPending:true)
            }
        }
        timer.resume()
    }
    private func read(_ c: NWConnection,id:UUID) {
        c.receiveMessage { [weak self, weak c] data,_,_,error in
            guard let self = self, let c = c, self.current(id) else { return }
            if let data = data { self.accept(data,id:id) }
            if error != nil { c.cancel(); self.connections.removeAll { $0 === c }; return }
            if self.connections.contains(where:{$0 === c}) { self.read(c,id:id) }
        }
    }
    private func accept(_ packet: Data,id:UUID) {
        lock.lock(); defer { lock.unlock() }
        guard request == id, alive, !ended, let config = config,
              let p = CapturePacket.decode(packet,token:config.token) else { return }
        lastPacket = Date()
        switch p.kind {
        case CapturePacket.start: started = true
        case CapturePacket.finish: ended = true
        case CapturePacket.heartbeat: started = true
        case CapturePacket.pcm:
            started = true
            if let previous = seq {
                let delta = p.sequence &- previous
                guard delta > 0 && delta < (1 << 31) else { return }
                lost += Int(delta - 1)
            }
            seq = p.sequence; received += 1
            if pending.count >= 10 { pending.removeFirst(); dropped += 1 }
            pending.append(p.data)
        default: break
        }
    }
    func drain() -> [Data] {
        lock.lock(); defer { lock.unlock() }
        let blocks = pending; pending.removeAll(keepingCapacity:true); return blocks
    }
    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(started:started,ended:ended,lastPacket:lastPacket,received:received,
                        lost:lost,dropped:dropped,failure:failure?.localizedDescription)
    }
    func stop() {
        // Invalidate immediately; a delayed listener ready callback cannot
        // resurrect this request or publish a new shared configuration.
        lock.lock(); request = nil; alive = false; started = false; ended = false
        failure = nil; lastPacket = nil; pending.removeAll(); lock.unlock()
        queue.async {
            self.lock.lock(); let stopped = self.request == nil; self.lock.unlock()
            if stopped { self.closeOnQueue() } // otherwise the newer start closes the previous listener
        }
    }
    private func failOnQueue(_ issue: BroadcastError,id:UUID) {
        lock.lock()
        guard request == id else { lock.unlock(); return }
        failure = issue; alive = false
        lock.unlock()
        resolve(.failure(issue))
        closeOnQueue()
    }
    private func resolve(_ result:Result<Void,Error>) {
        let callback=startup; startup=nil; callback?(result)
    }
    private func closeOnQueue(keepPending:Bool=false) {
        resolve(.failure(CancellationError()))
        statusTimer?.cancel(); statusTimer = nil
        listener?.stateUpdateHandler = nil; listener?.newConnectionHandler = nil
        listener?.cancel(); listener = nil
        connections.forEach { $0.cancel() }; connections.removeAll()
        lock.lock()
        let old = config
        alive = false; config = nil; if !keepPending { pending.removeAll() }; lock.unlock()
        old?.clearIfCurrent()
    }
}

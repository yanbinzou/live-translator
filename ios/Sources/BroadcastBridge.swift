import Foundation
import Network

// Loopback-only authenticated datagrams. Only a randomly generated session ID and
// port are stored in the App Group; neither PCM nor the API key is stored there.
struct BroadcastConfig: Codable, Equatable {
    static let group = "group.com.yanbinzou.livetranslator"
    let token: String
    let port: UInt16

    static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("active-broadcast.json")
    }
    static func read() -> Self? {
        guard let url = file, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func write() throws {
        guard let url = Self.file else { throw BroadcastError.group }
        try JSONEncoder().encode(self).write(to: url, options: [.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
    static func clear() { if let url = file { try? FileManager.default.removeItem(at: url) } }
}
enum BroadcastError: LocalizedError {
    case group, listener, inactive
    var errorDescription: String? {
        switch self {
        case .group: return "系统音频需要正确签名的广播扩展和 App Group；当前无法访问共享容器"
        case .listener: return "本机广播接收器启动失败"
        case .inactive: return "请先打开 Live Translator 并启动系统音频翻译"
        }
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
    }
    private let lock = NSLock()
    private let queue = DispatchQueue(label:"live-translator.broadcast.receiver")
    private var listener: NWListener?
    private var startup: ((Result<Void,Error>) -> Void)?
    private var connections: [NWConnection] = []
    private var config: BroadcastConfig?
    private var alive = false
    private var started = false, ended = false
    private var lastPacket: Date?
    private var seq: UInt32?
    private var received = 0, lost = 0, dropped = 0
    private var pending: [Data] = []
    func start(completion: @escaping (Result<Void,Error>) -> Void) {
        queue.async {
            self.closeOnQueue()
            guard BroadcastConfig.file != nil else { completion(.failure(BroadcastError.group)); return }
            self.startup = completion
            let params = NWParameters.udp
            params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
            do {
                let listener = try NWListener(using:params)
                self.listener = listener
                var completed = false
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self = self, let listener = listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        guard !completed, let port = listener.port?.rawValue, port > 0 else { return }
                        completed = true
                        let c = BroadcastConfig(token:UUID().uuidString,port:port)
                        do {
                            try c.write()
                            self.lock.lock()
                            self.config = c; self.alive = true; self.started = false; self.ended = false
                            self.lastPacket = nil; self.seq = nil; self.received = 0; self.lost = 0; self.dropped = 0
                            self.pending.removeAll()
                            self.lock.unlock()
                            self.resolve(.success(()))
                        } catch { self.resolve(.failure(error)); self.closeOnQueue() }
                    case .failed(let error):
                        if !completed { completed = true; self.resolve(.failure(error)) }
                        self.closeOnQueue()
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] c in
                    guard let self = self, self.listener === listener, self.connections.count < 4 else { c.cancel(); return }
                    self.connections.append(c)
                    c.start(queue:self.queue)
                    self.read(c)
                }
                listener.start(queue:self.queue)
                self.queue.asyncAfter(deadline:.now()+4) { [weak self,weak listener] in
                    guard let self = self, let listener = listener, self.listener === listener,!completed else { return }
                    completed = true; self.resolve(.failure(BroadcastError.listener)); self.closeOnQueue()
                }
            } catch { self.resolve(.failure(error)); self.closeOnQueue() }
        }
    }
    private func read(_ c: NWConnection) {
        c.receiveMessage { [weak self, weak c] data,_,_,error in
            guard let self = self, let c = c else { return }
            if let data = data { self.accept(data) }
            if error != nil { c.cancel(); self.connections.removeAll { $0 === c }; return }
            if self.connections.contains(where:{$0 === c}) { self.read(c) }
        }
    }
    private func accept(_ packet: Data) {
        lock.lock(); defer { lock.unlock() }
        guard alive, !ended, let config = config, let p = CapturePacket.decode(packet,token:config.token) else { return }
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
        return Snapshot(started:started,ended:ended,lastPacket:lastPacket,received:received,lost:lost,dropped:dropped)
    }
    func stop() {
        // Immediately invalidate the peer, even if the queue has not processed cancellation.
        lock.lock(); alive = false; pending.removeAll(); lock.unlock()
        queue.async { self.closeOnQueue() }
    }
    private func resolve(_ result:Result<Void,Error>) {
        let callback=startup; startup=nil; callback?(result)
    }
    private func closeOnQueue() {
        resolve(.failure(CancellationError()))
        listener?.stateUpdateHandler = nil; listener?.newConnectionHandler = nil
        listener?.cancel(); listener = nil
        connections.forEach { $0.cancel() }; connections.removeAll()
        lock.lock()
        if let c = config, BroadcastConfig.read() == c { BroadcastConfig.clear() }
        alive = false; config = nil; pending.removeAll(); lock.unlock()
    }
}

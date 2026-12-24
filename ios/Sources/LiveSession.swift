import Foundation

// Reject redirects for all credentials; no diagnostic URL or response bodies.
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor final class LiveSession {
    private let network: URLSession
    private let protector = NoRedirect()
    private var socket: URLSessionWebSocketTask?
    private var rx: Task<Void, Never>?
    private var tx: Task<Void, Never>?
    private var shutdown = false
    private(set) var ready = false
    private var outgoing: [(data: Data, voiced: Bool)] = []
    private var voicedSent = false
    var onFirstVoicedSent: ((UInt64) -> Void)?
    private var setupWait: CheckedContinuation<Void, Error>?
    private var setupTimer: Task<Void, Never>?
    private var inputEnded = false
    var onPCM: ((Data) -> Void)?
    var onTranscript: ((String, String) -> Void)?
    var onClosed: ((String, Bool) -> Void)?
    var onInterrupted: (() -> Void)?

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 3600
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        network = URLSession(configuration: cfg, delegate: protector, delegateQueue: nil)
    }
    func connect(key: String, lang: Language, direct: Bool, fastPhrases: Bool = false) async throws {
        let setup = Wire.setup(lang, fastPhrases: fastPhrases)
        let base = "wss://\(Wire.host)/ws/google.ai.generativelanguage.v1beta.GenerativeService."
        var request: URLRequest
        if direct {
            var components = URLComponents(string: base + "BidiGenerateContent")!
            components.queryItems = [URLQueryItem(name: "key", value: key)]
            request = URLRequest(url: components.url!)
        } else {
            let formatter = ISO8601DateFormatter()
            let now = Date()
            var mint = URLRequest(url: URL(string: "https://\(Wire.host)/v1beta/auth_tokens")!)
            mint.httpMethod = "POST"
            mint.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            mint.setValue("application/json", forHTTPHeaderField: "Content-Type")
            mint.httpBody = try JSONSerialization.data(withJSONObject: [
                "uses": 1, "expireTime": formatter.string(from: now.addingTimeInterval(600)),
                "newSessionExpireTime": formatter.string(from: now.addingTimeInterval(60)), "bidiGenerateContentSetup": setup])
            let (data, response): (Data, URLResponse)
            do { (data, response) = try await network.data(for: mint) }
            catch { throw LiveIssue.message("临时凭证申请失败（网络或 TLS）") }
            guard let http = response as? HTTPURLResponse else { throw LiveIssue.message("临时凭证响应无效") }
            guard (200..<300).contains(http.statusCode) else { throw LiveIssue.message(Wire.error(http.statusCode) + "；临时凭证申请未成功") }
            guard let token = try Wire.decode(data)["name"] as? String, !token.isEmpty else { throw LiveIssue.message("临时凭证响应缺少令牌") }
            request = URLRequest(url: URL(string: base + "BidiGenerateContentConstrained")!)
            request.setValue("Token " + token, forHTTPHeaderField: "Authorization")
        }
        guard !shutdown, !Task.isCancelled else { throw CancellationError() }
        let ws = network.webSocketTask(with: request)
        socket = ws
        ws.maximumMessageSize = 1_048_576
        ws.resume()
        try await ws.send(.string(try Wire.text(["setup": setup])))
        guard !shutdown else { throw CancellationError() }
        // Receiver starts only once, after continuation installation.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            setupWait = continuation
            setupTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self = self, !Task.isCancelled, !self.ready else { return }
                self.fail("连接超时", false)
            }
            rx = Task { [weak self] in guard let self = self else { return }; await self.readLoop() }
        }
    }

    private func readLoop() async {
        do {
            while !shutdown, let ws = socket {
                let message = try await ws.receive()
                let bytes: Data
                switch message {
                case .data(let d): bytes = d
                case .string(let s): bytes = Data(s.utf8)
                @unknown default: continue
                }
                let value = try Wire.decode(bytes)
                if let error = value["error"] as? [String: Any] {
                    let code = error["code"] as? Int ?? 0
                    fail(Wire.error(code), code == 409); return
                }
                if value["goAway"] != nil { fail("服务端请求轮换会话", true); return }
                if value["setupComplete"] != nil {
                    ready = true; setupTimer?.cancel()
                    setupWait?.resume(); setupWait = nil
                }
                if let content = value["serverContent"] as? [String: Any] {
                    if content["interrupted"] as? Bool == true { onInterrupted?() }
                    for pcm in try Wire.audio(value) { onPCM?(pcm) }
                    let a = (content["inputTranscription"] as? [String: Any])?["text"] as? String ?? ""
                    let b = (content["outputTranscription"] as? [String: Any])?["text"] as? String ?? ""
                    if !a.isEmpty || !b.isEmpty { onTranscript?(a,b) }
                }
            }
        } catch {
            guard !shutdown else { return }
            if let response = socket?.response as? HTTPURLResponse, response.statusCode >= 400 {
                fail(Wire.error(response.statusCode), false)
            } else {
                let code = socket?.closeCode.rawValue ?? 0
                fail(code > 0 && code != 1006 ? Wire.error(code) : "WebSocket 已断开（网络或 TLS）", code == 1006 || code == 1001 || code == 0)
            }
        }
    }
    // Cap 1 second of unsubmitted input. Drop oldest complete chunks instead of increasing delay.
    func send(_ pcm: Data, voiced: Bool = false) {
        guard ready, !shutdown, !inputEnded, pcm.count > 0, pcm.count <= 3200, pcm.count % 2 == 0 else { return }
        if outgoing.count >= 10 { outgoing.removeFirst() }
        outgoing.append((pcm, voiced))
        if tx == nil {
            tx = Task { [weak self] in
                guard let self = self else { return }
                defer { self.tx = nil }
                do {
                    while !self.shutdown, !self.outgoing.isEmpty, let ws = self.socket {
                        let block = self.outgoing.removeFirst()
                        try await ws.send(.string(try Wire.text(Wire.pcm(block.data))))
                        if block.voiced && !self.voicedSent && !self.shutdown {
                            self.voicedSent = true
                            self.onFirstVoicedSent?(DispatchTime.now().uptimeNanoseconds)
                        }
                    }
                    if self.inputEnded, !self.shutdown, let ws = self.socket {
                        try await ws.send(.string("{\"realtimeInput\":{\"audioStreamEnd\":true}}"))
                    }
                } catch {
                    if !self.shutdown {
                        if let response = self.socket?.response as? HTTPURLResponse, response.statusCode >= 400 {
                            self.fail(Wire.error(response.statusCode), false)
                        } else {
                            let close = self.socket?.closeCode.rawValue ?? 0
                            self.fail(close == 1008 ? Wire.error(close) : "上传音频中断", close != 1008)
                        }
                    }
                }
            }
        }
    }
    func endInput() {
        guard let ws = socket, ready, !shutdown, !inputEnded else { return }
        inputEnded = true
        if tx == nil { Task { try? await ws.send(.string("{\"realtimeInput\":{\"audioStreamEnd\":true}}")) } }
    }
    func stop() {
        guard !shutdown else { return }
        shutdown = true; ready = false
        setupTimer?.cancel(); setupWait?.resume(throwing: CancellationError()); setupWait = nil
        tx?.cancel(); rx?.cancel(); outgoing.removeAll()
        socket?.cancel(with: .normalClosure, reason: nil); socket = nil
        network.invalidateAndCancel()
    }
    private func fail(_ message: String, _ retry: Bool) {
        guard !shutdown else { return }
        if let waiter = setupWait {
            setupWait = nil; waiter.resume(throwing: LiveIssue.message(message)); stop()
        } else { stop(); onClosed?(message, retry) }
    }
}

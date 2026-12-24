import Foundation

// Reject redirects for all credentials; no diagnostic URL or response bodies.
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

// Per-session delivery state; captions, returned audio, and local playback
// complete independently. Silence in the target language is legitimate.
struct GracefulDrain {
    var endSentAt: Date?
    var lastVoiceSentAt: Date?
    var lastOutputAt: Date?
    var lastTranslatedAt: Date?
    var lastTurnCompleteAt: Date?
    var serverClosed = false
    func ready(now:Date) -> Bool {
        if serverClosed { return true }
        guard let end=endSentAt else { return false }
        let last=max(end,lastOutputAt ?? end)
        let boundary = lastTurnCompleteAt ?? .distantPast
        let noNewVoice = (lastVoiceSentAt ?? .distantPast) <= boundary
        return now.timeIntervalSince(last) >= (noNewVoice ? 3 : 8)
    }
    func unresolvedOutput() -> Bool {
        // No output at all can be valid when echoTargetLanguage=false.
        lastTranslatedAt.map { $0 > (lastTurnCompleteAt ?? .distantPast) } ?? false
    }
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
    private(set) var drainState=GracefulDrain()
    private(set) var sentBytes=0, returnedBytes=0, droppedInputFrames=0
    var onTurnBoundary: (() -> Void)?
    var onGoAway: (() -> Void)?
    var onPCM: ((Data) -> Void)?
    var onTranscript: ((String, String) -> Void)?
    var onInputLanguage: ((String?, String) -> Void)?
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
                "uses": 1, "expireTime": formatter.string(from: now.addingTimeInterval(1800)),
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
                if value["goAway"] != nil {
                    if !inputEnded { if let onGoAway=onGoAway { onGoAway() } else { fail("服务端请求轮换会话",true);return } }
                    // Provider still allows a short period before hard close.
                    // Keep receiving during a bounded ending instead of deleting queued speech.
                }
                if value["setupComplete"] != nil {
                    ready = true; setupTimer?.cancel()
                    setupWait?.resume(); setupWait = nil
                }
                if let content = value["serverContent"] as? [String: Any] {
                    if content["interrupted"] as? Bool == true { onInterrupted?() }
                    let pcmParts=try Wire.audio(value)
                    for pcm in pcmParts {
                        drainState.lastOutputAt=Date();drainState.lastTranslatedAt=Date();returnedBytes += pcm.count;onPCM?(pcm)
                    }
                    let original = content["inputTranscription"] as? [String: Any]
                    let a = original?["text"] as? String ?? ""
                    if !a.isEmpty { onInputLanguage?(original?["languageCode"] as? String,a) }
                    let b = (content["outputTranscription"] as? [String: Any])?["text"] as? String ?? ""
                    if !a.isEmpty || !b.isEmpty {
                        drainState.lastOutputAt=Date();if !b.isEmpty { drainState.lastTranslatedAt=Date() };onTranscript?(a,b)
                    }
                    // generationComplete may precede late transcript fragments.
                    if content["turnComplete"] as? Bool == true {
                        drainState.lastTurnCompleteAt=Date()
                        onTurnBoundary?()
                    } else if content["interrupted"] as? Bool == true {
                        onTurnBoundary?()
                    }
                }
            }
        } catch {
            guard !shutdown else { return }
            if inputEnded && socket?.closeCode == .normalClosure {
                // Preserve local audio/last drafts after a clean upstream close.
                // Whether generation was truncated is qualified by the caller.
                drainState.serverClosed=true
                stop();return
            }
            if let response = socket?.response as? HTTPURLResponse, response.statusCode >= 400 {
                fail(Wire.error(response.statusCode), false)
            } else {
                let code = socket?.closeCode.rawValue ?? 0
                fail(code > 0 && code != 1006 ? Wire.error(code) : "WebSocket 已断开（网络或 TLS）", code == 1006 || code == 1001 || code == 0)
            }
        }
    }
    // Cap 2 seconds of unsubmitted input; record every overflow rather than hide it.
    func send(_ pcm: Data, voiced: Bool = false) {
        guard ready, !shutdown, !inputEnded, pcm.count > 0, pcm.count <= 3200, pcm.count % 2 == 0 else { return }
        if outgoing.count >= 20 { outgoing.removeFirst();droppedInputFrames += 1 }
        outgoing.append((pcm, voiced))
        startSender()
    }
    private func startSender() {
        if tx == nil {
            tx = Task { [weak self] in
                guard let self = self else { return }
                defer { self.tx = nil }
                do {
                    while !self.shutdown, !self.outgoing.isEmpty, let ws = self.socket {
                        let block = self.outgoing.removeFirst()
                        try await ws.send(.string(try Wire.text(Wire.pcm(block.data))))
                        if !self.shutdown {
                            self.sentBytes += block.data.count
                            if block.voiced {
                                self.drainState.lastVoiceSentAt=Date()
                                if !self.voicedSent {
                                    self.voicedSent = true
                                    self.onFirstVoicedSent?(DispatchTime.now().uptimeNanoseconds)
                                }
                            }
                        }
                    }
                    if self.inputEnded, !self.shutdown,self.drainState.endSentAt == nil,let ws = self.socket {
                        try await ws.send(.string("{\"realtimeInput\":{\"audioStreamEnd\":true}}"))
                        self.drainState.endSentAt=Date()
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
        guard socket != nil, ready, !shutdown, !inputEnded else { return }
        inputEnded=true
        startSender()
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
        } else { if inputEnded { drainState.serverClosed=true };stop(); onClosed?(message, retry) }
    }
}

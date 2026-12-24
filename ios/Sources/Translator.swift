import Foundation
import AVFoundation
import SwiftUI
import UIKit

@MainActor final class Translator: ObservableObject {
    enum Mode: String, CaseIterable { case conversation = "面对面", media = "本地媒体" }
    enum Direction: String, CaseIterable { case both = "自动双向", left = "译给我", right = "译给对方" }
    @Published var mode: Mode = .conversation { didSet { UserDefaults.standard.set(mode.rawValue, forKey: "v2.mode");  } }
    @Published var left: Language = .chinese { didSet { UserDefaults.standard.set(left.rawValue, forKey: "v2.left");  } }
    @Published var right: Language = .english { didSet { UserDefaults.standard.set(right.rawValue, forKey: "v2.right");  } }
    @Published var fastPhrases = true { didSet { UserDefaults.standard.set(fastPhrases, forKey: "v2.fastPhrases") } }
    @Published var latencyText = "开始一段新会话后显示统计"
    @Published private(set) var latencyBadges: [AudioLatencyBadge] = []
    @Published var direct = false { didSet { UserDefaults.standard.set(direct, forKey: "v2.direct");  } }
    @Published var swapped = false { didSet { UserDefaults.standard.set(swapped, forKey: "v2.swapped"); applyControls() } }
    @Published var mono = false { didSet { UserDefaults.standard.set(mono, forKey: "v2.mono"); applyControls() } }
    @Published var direction: Direction = .both { didSet { UserDefaults.standard.set(direction.rawValue, forKey: "v2.direction"); if active { restart() }; applyControls() } }
    @Published var leftGain: Double = 1 { didSet { UserDefaults.standard.set(leftGain, forKey: "v2.leftGain"); applyControls() } }
    @Published var rightGain: Double = 1 { didSet { UserDefaults.standard.set(rightGain, forKey: "v2.rightGain"); applyControls() } }
    @Published var sourceGain: Double = 0.1 { didSet { UserDefaults.standard.set(sourceGain, forKey: "v2.sourceGain"); media.player.volume = Float(sourceGain) } }
    @Published var status = "待机"
    @Published var keySaved = KeyStore.get() != nil
    @Published var active = false
    @Published var busy = false
    @Published var paused = false
    @Published var input = ""
    @Published var translatedLeft = ""
    @Published var translatedRight = ""
    @Published var route = ""
    @Published var mediaName = ""
    @Published var mediaPosition: Double = 0
    @Published var mediaDuration: Double = 0
    @Published var inputLevel: Double = 0
    let audio = AudioIO()
    let media = MediaInput()
    private var sessions: [Int: LiveSession] = [:]
    private var connectTask: Task<Void,Never>?
    private var tickTask: Task<Void,Never>?
    private var rotation: Task<Void,Never>?
    private var diagnosticTask: Task<Void,Never>?
    private var generation = UUID()
    private var retries = 0
    private var observers: [NSObjectProtocol] = []
    private var diagnostics = false
    private var mediaHeadphones = false
    private var trace = FirstAudioTiming()
    private var traceChannels: [Int] = []
    private var lastTraceUpdate = Date.distantPast
    private var traceEngaged = false

    init() {
        let defaults = UserDefaults.standard
        mode = Mode(rawValue: defaults.string(forKey:"v2.mode") ?? "") ?? .conversation
        left = Language(rawValue: defaults.string(forKey:"v2.left") ?? "") ?? .chinese
        right = Language(rawValue: defaults.string(forKey:"v2.right") ?? "") ?? .english
        direct = defaults.bool(forKey:"v2.direct")
        fastPhrases = defaults.object(forKey:"v2.fastPhrases") as? Bool ?? true
        swapped = defaults.bool(forKey:"v2.swapped"); mono = defaults.bool(forKey:"v2.mono")
        direction = Direction(rawValue:defaults.string(forKey:"v2.direction") ?? "") ?? .both
        leftGain = defaults.object(forKey:"v2.leftGain") as? Double ?? 1
        rightGain = defaults.object(forKey:"v2.rightGain") as? Double ?? 1
        sourceGain = defaults.object(forKey:"v2.sourceGain") as? Double ?? 0.1
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.routeChanged() }
        })
        observers.append(nc.addObserver(forName: UIAccessibility.monoAudioStatusDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.routeChanged() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.began.rawValue {
                Task { @MainActor in self?.stop("系统音频被中断，请重新开始") }
            }
        })
    }
    func applyControls() {
        let isMedia = mode == .media
        audio.output.controls(l: Float(leftGain), r: Float(rightGain), swap: !isMedia && swapped,
            left: isMedia || direction != .right, right: !isMedia && direction != .left,
            mono: isMedia || mono)
    }
    func saveKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { status = "请输入 API Key"; return }
        do { stop(); try KeyStore.set(k); keySaved = true; status = "API Key 已加密保存在本机 Keychain" }
        catch { status = "Keychain 保存失败" }
    }
    func removeKey() {
        do { stop(); try KeyStore.delete(); keySaved = false; status = "已删除 API Key" }
        catch { status = "删除失败" }
    }
    func connectionTest() {
        stop()
        guard let key = KeyStore.get() else { status = "请先保存 API Key"; return }
        busy = true; status = "连接测试中（只检查鉴权和握手）"
        let epoch = generation
        let session = LiveSession()
        sessions[0] = session
        connectTask = Task { [weak self] in
            do {
                guard let self = self else { return }
                try await session.connect(key: key, lang: self.left, direct: self.direct, fastPhrases: self.fastPhrases)
                guard self.generation == epoch else { return }
                self.stop("连接握手成功；尚未验证实际语音")
            } catch {
                guard let self = self, self.generation == epoch else { return }
                self.stop(self.safe(error))
            }
        }
    }
    private func safe(_ error: Error) -> String {
        if let issue = error as? LiveIssue { return issue.localizedDescription }
        return "网络、权限或音频操作失败（详见系统设置）"
    }
    func start() {
        stop(); retries = 0; input = ""; translatedLeft = ""; translatedRight = ""
        launch()
    }
    func resume() { guard paused else { return }; stop(); retries = 0; launch() }
    private func launch() {
        guard let key = KeyStore.get() else { status = "请先保存 API Key"; return }
        guard mode != .conversation || left != right else { status = "请选择两种不同语言"; return }
        guard mode != .conversation || !mono || direction != .both else { status = "双耳同声降级请先选择一个翻译方向"; return }
        guard mode != .media || media.loaded else { status = "请选择本地音视频"; return }
        let epoch = generation
        busy = true; paused = false; status = "正在连接 Gemini Live..."
        let isMedia = mode == .media
        let config: [(Int,Language)] = isMedia ? [(0,left)] :
            (direction == .left ? [(0,left)] : (direction == .right ? [(1,right)] : [(0,left),(1,right)]))
        trace = FirstAudioTiming()
        latencyBadges = []
        traceChannels = config.map { $0.0 }
        latencyText = "正在建立连接，尚未采集音频"
        lastTraceUpdate = .distantPast
        traceEngaged = false
        connectTask = Task { [weak self] in
            guard let self = self else { return }
            do {
                if !isMedia {
                    let allowed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool,Never>) in
                        AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
                    }
                    guard self.generation == epoch, !Task.isCancelled else { return }
                    guard allowed else { throw LiveIssue.message("麦克风权限被拒绝，请打开系统设置") }
                }
                // Both sessions establish before microphone/media input starts.
                for (channel, language) in config {
                    let session = LiveSession()
                    self.sessions[channel] = session
                    session.onPCM = { [weak self] pcm in
                        guard let self = self, self.generation == epoch, self.active else { return }
                        self.trace.noteReceived(channel,DispatchTime.now().uptimeNanoseconds)
                        self.audio.output.enqueue(pcm, channel: channel)
                    }
                    session.onFirstVoicedSent = { [weak self] time in
                        guard let self = self, self.generation == epoch else { return }
                        self.trace.noteSent(channel,time)
                    }
                    session.onInterrupted = { [weak self] in
                        guard let self = self, self.generation == epoch else { return }
                        self.audio.output.clear(channel: channel)
                    }
                    session.onTranscript = { [weak self] a,b in
                        guard let self = self, self.generation == epoch else { return }
                        if channel == config.first?.0 { self.input = String((self.input+a).suffix(4000)) }
                        if channel == 0 { self.translatedLeft = String((self.translatedLeft+b).suffix(4000)) }
                        else { self.translatedRight = String((self.translatedRight+b).suffix(4000)) }
                    }
                    session.onClosed = { [weak self] reason, retry in
                        guard let self = self, self.generation == epoch else { return }
                        self.connectionLost(reason, retry: retry)
                    }
                    try await session.connect(key: key, lang: language, direct: self.direct, fastPhrases: self.fastPhrases)
                    guard self.generation == epoch, !Task.isCancelled else { session.stop(); return }
                }
                guard self.generation == epoch else { return }
                try self.audio.start(microphone: !isMedia, requireStereo: !isMedia && !self.mono)
                self.applyControls()
                self.audio.output.resetTiming()
                self.traceEngaged = true
                if isMedia { try self.media.begin() }
                self.route = self.audio.routeLabel; self.mediaHeadphones = isMedia && self.audio.externalOutput; self.active = true; self.busy = false; self.status = "真实音频传输中；等待译文"
                self.tickTask = Task { [weak self] in guard let self = self else { return }; await self.pump(epoch: epoch, isMedia: isMedia) }
                let rotateAfter: UInt64 = self.direct ? 55 * 60 : 8 * 60
                self.rotation = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: rotateAfter * 1_000_000_000)
                    guard let self = self,!Task.isCancelled,self.generation == epoch else { return }
                    self.stop("已到会话轮换时间")
                    self.retries = 0
                    self.launch()
                }
            } catch {
                guard self.generation == epoch else { return }
                self.stop(self.safe(error))
            }
        }
    }
    private func pump(epoch: UUID, isMedia: Bool) async {
        var lastSignal = Date()
        var finishDeadline: Date?
        while !Task.isCancelled, generation == epoch, active {
            do {
                let data: [Data]
                if isMedia { data = try media.drain() } else { data = audio.drain() }
                if isMedia { let t = media.player.currentTime().seconds; if t.isFinite { mediaPosition=t } }
                var energy: Double = 0; var sampleCount = 0
                for block in data {
                    var frameEnergy: Double = 0; var frameCount = 0
                    block.withUnsafeBytes { bytes in
                        for i in stride(from: 0, to: bytes.count - bytes.count%2, by: 2) {
                            let value = Double(Int16(bitPattern: UInt16(bytes[i]) | (UInt16(bytes[i+1])<<8)))/32768
                            frameEnergy += value * value; frameCount += 1
                        }
                    }
                    energy += frameEnergy; sampleCount += frameCount
                    let voiced = frameCount > 0 && sqrt(frameEnergy / Double(frameCount)) >= 0.008
                    if voiced { trace.noteInput(DispatchTime.now().uptimeNanoseconds) }
                    for s in sessions.values { s.send(block, voiced: voiced) }
                }
                if sampleCount > 0 {
                    inputLevel = min(1,sqrt(energy/Double(sampleCount))*4)
                    if inputLevel > 0.003 { lastSignal = Date() }
                }
                if isMedia && (media.ended || (mediaDuration > 0 && mediaPosition >= mediaDuration-0.05)) && finishDeadline == nil {
                    for s in sessions.values { s.endInput() }
                    finishDeadline = Date().addingTimeInterval(6)
                }
                if Date().timeIntervalSince(lastTraceUpdate) >= 0.5 { refreshTrace() }
                if let finish = finishDeadline, Date() >= finish { stop("播放结束"); return }
                if Date().timeIntervalSince(lastSignal) > 115 && finishDeadline == nil {
                    stop("超过 115 秒未检测到有效音频，已停止；可手动重新开始"); return
                }
            } catch { stop(safe(error)); return }
            try? await Task.sleep(nanoseconds: isMedia ? 30_000_000 : 10_000_000)
        }
    }
    private func refreshTrace(final: Bool = false) {
        guard traceEngaged else { return }
        let session = AVAudioSession.sharedInstance()
        let snapshot = audio.output.snapshot()
        let next = trace.badges(channels:traceChannels, output:snapshot,
                                now:DispatchTime.now().uptimeNanoseconds, measuring:!final)
        if next != latencyBadges { latencyBadges = next }
        latencyText = trace.report(channels:traceChannels, output: snapshot,
                                   ioMs:Int(session.ioBufferDuration*1000), routeMs:Int(session.outputLatency*1000))
        lastTraceUpdate = Date()
    }
    private func connectionLost(_ reason: String, retry: Bool) {
        stop(reason)
        if retry && retries < 3 {
            retries += 1
            let delay = UInt64(1 << retries)
            status = reason + "；\(delay) 秒后重连 \(retries)/3"
            busy = true
            let epoch = generation
            connectTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard let self = self,self.generation == epoch,!Task.isCancelled else { return }
                self.launch()
            }
        }
    }
    private func restart() { stop(); launch() }
    func pause() { guard active || busy else { return }; stop("已暂停"); paused = true }
    func stop(_ message: String = "已停止") {
        refreshTrace(final:true); traceEngaged=false
        generation = UUID()
        active = false; busy = false; paused = false; diagnostics = false
        connectTask?.cancel(); connectTask = nil; tickTask?.cancel(); tickTask=nil
        rotation?.cancel(); rotation=nil; diagnosticTask?.cancel(); diagnosticTask=nil
        for s in sessions.values { s.stop() }; sessions.removeAll()
        media.pause(); audio.stop(); inputLevel = 0
        status=message
    }
    private func routeChanged() {
        route = audio.routeLabel
        if active && mode == .conversation && (!audio.builtInMic || (!mono && !audio.stereoHeadphones)) {
            stop("耳机或内置麦克风路由已变化；请重新连接后开始")
        }
        if active && mode == .media && mediaHeadphones && !audio.externalOutput { stop("媒体耳机已断开，已停止输出和上传") }
        if diagnostics && !audio.stereoHeadphones { stop("测试耳机已断开") }
    }
    func load(_ url: URL) {
        stop()
        do {
            try media.open(url); mediaName = media.fileName; mediaDuration = media.duration; mediaPosition=0
            media.player.volume=Float(sourceGain); status="已选媒体；仅上传音轨 PCM，不保存音频"
        } catch {
            mediaName=""; mediaDuration=0; mediaPosition=0; status=safe(error)
        }
    }
    func seek(_ pos: Double) {
        let resume = active
        stop("正在跳转...")
        let epoch = generation
        mediaPosition = pos; input=""; translatedLeft=""; translatedRight=""
        media.seek(pos) { [weak self] in
            guard let self = self,self.generation == epoch else { return }
            self.status="跳转完成"; if resume { self.launch() }
        }
    }
    func testChannels() {
        stop()
        do {
            try audio.start(microphone: false, requireStereo: true)
            audio.output.controls(l: 1, r: 1, swap: false, left: true, right: true, mono: false)
            diagnostics=true; route=audio.routeLabel; status="左耳测试音"
            let epoch = generation
            audio.diagnostic(channel: 0)
            diagnosticTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self = self,self.generation == epoch,!Task.isCancelled else { return }
                self.status="右耳测试音"; self.audio.diagnostic(channel: 1)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard self.generation == epoch,!Task.isCancelled else { return }
                self.stop("声道测试已播放；请听辨左右是否完全分离")
            }
        } catch { stop(safe(error)) }
    }
}

import Foundation
import AVFoundation
import SwiftUI
import UIKit

@MainActor final class Translator: ObservableObject {
    enum Mode: String, CaseIterable {
        case conversation = "面对面", speaker = "扬声器对话", media = "本地媒体", external = "系统音频"
        var dialog: Bool { self == .conversation || self == .speaker }
        var title: String {
            switch self { case .conversation:return "双耳同传";case .speaker:return "扬声器对话";case .media,.external:return "媒体翻译" }
        }
    }
    enum Direction: String, CaseIterable { case both = "自动双向", left = "译给我", right = "译给对方" }
    @Published var mode: Mode = .conversation { didSet { UserDefaults.standard.set(mode.rawValue, forKey: "v2.mode");  } }
    @Published var left: Language = .chinese { didSet { UserDefaults.standard.set(left.rawValue, forKey: "v2.left");  } }
    @Published var right: Language = .english { didSet { UserDefaults.standard.set(right.rawValue, forKey: "v2.right");  } }
    @Published var catchUp = false { didSet { UserDefaults.standard.set(catchUp,forKey:"v31.catchUp") } }
    @Published private(set) var playbackRate: Float = 1
    @Published private(set) var broadcastReady = false
    @Published private(set) var broadcastStarted = false
    @Published private(set) var broadcastStats = "尚未启动系统广播"
    private let broadcast = BroadcastReceiver()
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
    #if DEBUG
    private(set) var captionLayoutPreview = false
    #endif
    @Published private(set) var input = CaptionTrack()
    @Published private(set) var translatedLeft = CaptionTrack()
    @Published private(set) var translatedRight = CaptionTrack()
    @Published var route = ""
    @Published private(set) var headphonesDetected = false
    private var manualScene = false
    @Published var mediaName = ""
    @Published var mediaPosition: Double = 0
    @Published var mediaDuration: Double = 0
    @Published var inputLevel: Double = 0
    @Published private(set) var speakerPlaybackMute = false
    private var speakerMutedFrames = 0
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
    private var privateHeadphones = false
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
        catchUp = defaults.object(forKey:"v31.catchUp") as? Bool ?? false
        swapped = defaults.bool(forKey:"v2.swapped"); mono = defaults.bool(forKey:"v2.mono")
        direction = Direction(rawValue:defaults.string(forKey:"v2.direction") ?? "") ?? .both
        leftGain = defaults.object(forKey:"v2.leftGain") as? Double ?? 1
        rightGain = defaults.object(forKey:"v2.rightGain") as? Double ?? 1
        sourceGain = defaults.object(forKey:"v2.sourceGain") as? Double ?? 0.1
        updateRouteRecommendation()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--caption-layout-preview") {
            captionLayoutPreview = true
            input.append("请问，这个多少钱？我想买两个。可以刷卡吗？")
            translatedLeft.append("你好，欢迎光临。这个商品一千日元。可以使用信用卡付款。")
            translatedRight.append("すみません、これはいくらですか？二つ買いたいです。カードは使えますか？")
        }
        #endif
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
                Task { @MainActor in if let self=self,self.active || self.busy { self.stop("系统音频被中断，请重新开始") } }
            }
        })
    }
    func chooseMode(_ value:Mode) {
        guard value != mode,!busy,!paused else { return }
        manualScene=true
        if active {
            guard mode.dialog,value.dialog else { return }
            switchDialogOutput(to:value)
        } else { mode=value }
    }
    private func switchDialogOutput(to desired:Mode) {
        let previous=mode
        // Speaker is always bidirectional. An ear session may deliberately have
        // only one target; rebuild the network only if the missing target is needed.
        if desired == .speaker && sessions.count != 2 {
            stop(); mode=desired; launch(); return
        }
        // The session and queued PCM are retained; briefly rebuild only the local
        // audio graph. iOS can reject the requested route or change its format.
        audio.stop(clearOutput:false)
        mode=desired; applyControls()
        do {
            try audio.start(microphone:true,requireStereo:desired == .conversation && !mono,
                            speaker:desired == .speaker,catchUp:catchUp,
                            requireHeadphones:desired == .conversation,preserveOutput:true)
            route=audio.routeLabel;headphonesDetected=audio.externalOutput
            privateHeadphones=desired == .conversation && audio.externalOutput
            status=desired == .speaker ? "已切换手机扬声器" : "已切换双耳同传"
        } catch {
            // Fail closed for private output, never fall through to loudspeaker.
            audio.stop(clearOutput:false); mode=previous; applyControls()
            if desired == .conversation {
                // Returning to the previously selected speaker mode after an explicit
                // private-mode request could expose speech. Stop the session instead.
                stop("无法切换到耳机，已停止；请在控制中心选择耳机后开始")
                return
            }
            do {
                try audio.start(microphone:true,requireStereo:!mono,speaker:false,
                                catchUp:catchUp,requireHeadphones:true,preserveOutput:true)
                route=audio.routeLabel;headphonesDetected=audio.externalOutput
                privateHeadphones=true;status="扬声器切换失败；仍使用耳机"
            } catch { stop("音频路由切换失败，已停止") }
        }
    }
    private func updateRouteRecommendation() {
        route=audio.routeLabel
        headphonesDetected=audio.externalOutput
        if !active && !busy && !paused && !diagnostics && !manualScene && mode.dialog {
            let recommended:Mode = headphonesDetected ? .conversation : .speaker
            if mode != recommended { mode=recommended }
        }
    }
    func applyControls() {
        let mediaMode = !mode.dialog
        let selected = Self.channels(for: mode, direction: direction)
        audio.output.controls(l: Float(leftGain), r: Float(rightGain), swap: mode == .conversation && swapped,
            left: selected.contains(0), right: selected.contains(1),
            mono: mediaMode || mode == .speaker || (mode == .conversation && mono))
    }
    static func channels(for mode:Mode, direction:Direction) -> [Int] {
        if !mode.dialog { return [0] }
        if mode == .speaker || direction == .both { return [0,1] }
        return direction == .left ? [0] : [1]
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
                try await session.connect(key: key, lang: self.left, direct: self.direct, fastPhrases: false)
                guard self.generation == epoch else { return }
                self.stop("连接握手成功；尚未验证实际语音")
            } catch {
                guard let self = self, self.generation == epoch else { return }
                self.stop(self.safe(error))
            }
        }
    }
    private func safe(_ error: Error) -> String {
        if let issue = error as? BroadcastError { return issue.localizedDescription }
        if let issue = error as? LiveIssue { return issue.localizedDescription }
        let e=error as NSError
        return "操作失败（\(e.domain) / \(e.code)）；检查网络、权限或音频设置"
    }
    func start() {
        stop(); retries = 0; input = CaptionTrack(); translatedLeft = CaptionTrack(); translatedRight = CaptionTrack()
        launch()
    }
    func resume() { guard paused else { return }; stop(); retries = 0; launch() }
    private func launch() {
        guard let key = KeyStore.get() else { status = "请先保存 API Key"; return }
        guard !mode.dialog || left != right else { status = "请选择两种不同语言"; return }
        guard mode != .conversation || !mono || direction != .both else { status = "双耳同声降级请先选择一个翻译方向"; return }
        guard mode != .media || media.loaded else { status = "请选择本地音视频"; return }
        let epoch = generation
        busy = true; paused = false; status = "正在连接 Gemini Live..."
        let isMedia = mode == .media
        let isExternal = mode == .external
        let isSpeaker = mode == .speaker
        let config: [(Int,Language)] = Self.channels(for:mode,direction:direction).map { ($0, $0 == 0 ? left : right) }
        trace = FirstAudioTiming()
        latencyBadges = []
        broadcastStats = "尚未启动系统广播"
        traceChannels = config.map { $0.0 }
        latencyText = "正在建立连接，尚未采集音频"
        lastTraceUpdate = .distantPast
        traceEngaged = false
        speakerMutedFrames=0; speakerPlaybackMute=false
        connectTask = Task { [weak self] in
            guard let self = self else { return }
            do {
                if isExternal { try BroadcastConfig.preflight() }
                if !isMedia && !isExternal {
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
                        if !self.status.contains("正在播放译文") { self.status = "正在播放译文" }
                    }
                    session.onFirstVoicedSent = { [weak self] time in
                        guard let self = self, self.generation == epoch else { return }
                        self.trace.noteSent(channel,time)
                    }
                    session.onInterrupted = { [weak self] in
                        guard let self = self, self.generation == epoch else { return }
                        // Translation is not an interruptible voice assistant: preserve already received PCM.
                        self.audio.output.noteInterruption(channel)
                    }
                    session.onTranscript = { [weak self] a,b in
                        guard let self = self, self.generation == epoch else { return }
                        if channel == config.first?.0 { self.input.append(a) }
                        if channel == 0 { self.translatedLeft.append(b) }
                        else { self.translatedRight.append(b) }
                    }
                    session.onClosed = { [weak self] reason, retry in
                        guard let self = self, self.generation == epoch else { return }
                        self.connectionLost(reason, retry: retry)
                    }
                    try await session.connect(key: key, lang: language, direct: self.direct, fastPhrases: false)
                    guard self.generation == epoch, !Task.isCancelled else { session.stop(); return }
                }
                guard self.generation == epoch else { return }
                if isExternal {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void,Error>) in
                        self.broadcast.start { result in continuation.resume(with:result) }
                    }
                    guard self.generation == epoch,!Task.isCancelled else { return }
                }
                try self.audio.start(microphone: !isMedia && !isExternal,
                    requireStereo: self.mode == .conversation && !self.mono,
                    speaker:isSpeaker,external:isExternal,catchUp:self.catchUp,requireHeadphones:self.mode == .conversation)
                self.applyControls()
                self.audio.output.resetTiming()
                self.traceEngaged = true
                if isMedia { try self.media.begin() }
                self.route = self.audio.routeLabel; self.headphonesDetected = self.audio.externalOutput; self.mediaHeadphones = (isMedia || isExternal) && self.audio.externalOutput
                self.privateHeadphones = self.mode == .conversation && self.audio.externalOutput
                self.active = true; self.busy = false
                self.broadcastReady = isExternal; self.broadcastStarted = false
                self.status = isExternal ? "已连接，请点击系统广播按钮" : "真实音频传输中；等待译文"
                self.tickTask = Task { [weak self] in guard let self = self else { return }; await self.pump(epoch: epoch, isMedia: isMedia, isExternal: isExternal) }
                let rotateAfter: UInt64 = self.direct ? 55 * 60 : 8 * 60
                self.rotation = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: rotateAfter * 1_000_000_000)
                    guard let self = self,!Task.isCancelled,self.generation == epoch else { return }
                    self.stop(isExternal ? "系统广播会话已到轮换时间，请重新开始" : "已到会话轮换时间")
                    self.retries = 0
                    if !isExternal { self.launch() }
                }
            } catch {
                guard self.generation == epoch else { return }
                self.stop(self.safe(error))
            }
        }
    }
    private func pump(epoch: UUID, isMedia: Bool, isExternal: Bool) async {
        var lastSignal = Date()
        var finishDeadline: Date?
        let externalDeadline = Date().addingTimeInterval(90)
        var lastRateUpdate = Date.distantPast
        var lastMicFrame = Date()
        var micRestarted = false
        var receivedVoice = false
        while !Task.isCancelled, generation == epoch, active {
            do {
                let data: [Data]
                if isExternal {
                    let bs = broadcast.snapshot()
                    if let failure=bs.failure { stop(failure); return }
                    if bs.ended { stop("系统广播已结束"); return }
                    if bs.started {
                        if !broadcastStarted { broadcastStarted = true; status = "系统广播已启动；等待可捕获的音频" }
                        if let last = bs.lastPacket, Date().timeIntervalSince(last) > 8 {
                            stop("广播中断，请返回应用重新开启"); return
                        }
                    } else if Date() > externalDeadline { stop("未开启系统广播"); return }
                    data = broadcast.drain()
                    if Date().timeIntervalSince(lastTraceUpdate) >= 0.5 {
                        broadcastStats = "已接收 \(bs.received) 个 PCM 帧 · 丢包 \(bs.lost) · 积压丢弃 \(bs.dropped)"
                        if bs.started && bs.received == 0 { status = "系统广播已开启；尚无可捕获的声音" }
                        else if bs.started && !status.contains("正在播放译文") { status = "系统音频传输中；等待译文" }
                    }
                } else if isMedia { data = try media.drain() } else { data = audio.drain() }
                if !isMedia && !isExternal {
                    if !data.isEmpty { lastMicFrame=Date() }
                    else if Date().timeIntervalSince(lastMicFrame)>4 {
                        if micRestarted { stop("麦克风未返回 PCM，请检查麦克风权限或音频路由；设置中可看诊断"); return }
                        micRestarted=true; status="麦克风未返回 PCM，正在重建收音引擎"
                        try audio.start(microphone:true,requireStereo:mode == .conversation && !mono,
                                        speaker:mode == .speaker,catchUp:catchUp,
                                        requireHeadphones:mode == .conversation,preserveOutput:true)
                        lastMicFrame=Date(); applyControls()
                    }
                }
                if isMedia { let t = media.player.currentTime().seconds; if t.isFinite { mediaPosition=t } }
                var energy: Double = 0; var sampleCount = 0
                let gate = mode == .speaker && audio.output.recentlyAudible(tailMs:450)
                if speakerPlaybackMute != gate { speakerPlaybackMute=gate }
                for block in data {
                    if gate {
                        speakerMutedFrames += block.count / 2
                        for s in sessions.values { s.send(Data(repeating:0,count:block.count), voiced:false) }
                        continue
                    }
                    var frameEnergy: Double = 0; var frameCount = 0
                    block.withUnsafeBytes { bytes in
                        for i in stride(from: 0, to: bytes.count - bytes.count%2, by: 2) {
                            let value = Double(Int16(bitPattern: UInt16(bytes[i]) | (UInt16(bytes[i+1])<<8)))/32768
                            frameEnergy += value * value; frameCount += 1
                        }
                    }
                    energy += frameEnergy; sampleCount += frameCount
                    let voiced = frameCount > 0 && sqrt(frameEnergy / Double(frameCount)) >= 0.008
                    if voiced {
                        trace.noteInput(DispatchTime.now().uptimeNanoseconds)
                        if !receivedVoice && !isMedia && !isExternal {
                            receivedVoice=true
                            status="已收到麦克风声音，等待译文"
                        }
                    }
                    for s in sessions.values { s.send(block, voiced: voiced) }
                }
                if gate { inputLevel=0; lastSignal=Date() }
                else if sampleCount > 0 {
                    inputLevel = min(1,sqrt(energy/Double(sampleCount))*4)
                    if inputLevel > 0.003 { lastSignal = Date() }
                }
                if !isMedia && !isExternal && !receivedVoice && Date().timeIntervalSince(lastSignal)>6 && !gate {
                    status="麦克风已启动但未检测到有效人声，请靠近手机说话"
                }
                if isMedia && (media.ended || (mediaDuration > 0 && mediaPosition >= mediaDuration-0.05)) && finishDeadline == nil {
                    for s in sessions.values { s.endInput() }
                    finishDeadline = Date().addingTimeInterval(6)
                }
                if Date().timeIntervalSince(lastRateUpdate) >= 0.15 {
                    audio.updateRate(enabled:catchUp,queued:audio.output.snapshot().queued)
                    if playbackRate != audio.rate { playbackRate=audio.rate }
                    lastRateUpdate=Date()
                }
                if Date().timeIntervalSince(lastTraceUpdate) >= 0.5 {
                    input.flushIfIdle(); translatedLeft.flushIfIdle(); translatedRight.flushIfIdle()
                    refreshTrace()
                }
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
            + "\n变速引擎报告延迟 \(audio.effectLatencyMs) ms · 当前播放速率 \(String(format:"%.2f",audio.rate))×"
            + "\n"+audio.micReport+"\n"+audio.output.metrics()
            + (mode == .speaker ? "\n防回声暂停收音 \(speakerMutedFrames*1000/16000) ms" : "")
            + (mode == .external ? "\n" + broadcastStats : "")
        lastTraceUpdate = Date()
    }
    private func connectionLost(_ reason: String, retry: Bool) {
        stop(reason)
        if retry && mode != .external && retries < 3 {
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
    func didEnterBackground() { if (active || busy) && (mode != .external || !active) { stop("切到后台，已停止上传音频") } }
    func stop(_ message: String = "已停止") {
        refreshTrace(final:true); traceEngaged=false
        generation = UUID()
        active = false; busy = false; paused = false; diagnostics = false
        connectTask?.cancel(); connectTask = nil; tickTask?.cancel(); tickTask=nil
        rotation?.cancel(); rotation=nil; diagnosticTask?.cancel(); diagnosticTask=nil
        for s in sessions.values { s.stop() }; sessions.removeAll()
        broadcast.stop(); broadcastReady=false; broadcastStarted=false; playbackRate=1
        media.pause(); audio.stop(); inputLevel = 0; speakerPlaybackMute=false
        status=message
    }
    private func routeChanged() {
        updateRouteRecommendation()
        if active && mode == .conversation && (!audio.builtInMic || (!mono && !audio.stereoHeadphones) || (privateHeadphones && !audio.externalOutput)) {
            stop("耳机或内置麦克风路由已变化；请重新连接后开始")
        }
        if active && !mode.dialog && mediaHeadphones && !audio.externalOutput { stop("媒体耳机已断开，已停止输出和上传") }
        if active && mode == .speaker && !AVAudioSession.sharedInstance().currentRoute.outputs.contains(where:{$0.portType == .builtInSpeaker}) { stop("扬声器路由失效，请重新开始") }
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
        mediaPosition = pos; input=CaptionTrack(); translatedLeft=CaptionTrack(); translatedRight=CaptionTrack()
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

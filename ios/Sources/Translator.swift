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
    @Published var left: Language = Language.systemDefault { didSet { UserDefaults.standard.set(left.rawValue, forKey: "v2.left");  } }
    @Published var right: Language = .english { didSet { UserDefaults.standard.set(right.rawValue, forKey: "v2.right");  } }
    @Published var autoPeer = true { didSet {
        UserDefaults.standard.set(autoPeer,forKey:"v31.autoPeer")
        detectedPeer=nil; detector=PeerLanguageDetector()
    } }
    @Published private(set) var detectedPeer: Language?
    @Published private(set) var peerConnecting = false
    private var detector=PeerLanguageDetector()
    private var peerTask: Task<Void,Never>?
    var peerLabel: String { autoPeer ? (detectedPeer?.label ?? "\(fallbackPeer.label)（识别中）") : right.label }
    var fallbackPeer: Language { Self.provisionalPeer(own:left,preferred:right) }
    static func provisionalPeer(own:Language,preferred:Language) -> Language {
        // Always have a distinct, visible target even when the user speaks first.
        if !preferred.sameSpokenLanguage(as:own) { return preferred }
        return own.sameSpokenLanguage(as:.english) ? .chinese : .english
    }
    var peerHint: String? {
        guard mode.dialog,autoPeer,active,!finishing else { return nil }
        if peerConnecting { return "已识别：\(peerLabel) · 正在连接反向翻译，请稍候" }
        if detectedPeer == nil { return "可先说话，暂译为\(fallbackPeer.label)；听到对方后自动确认语言" }
        return "本次对话语言已锁定；识别错误可停止后手动更改"
    }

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
    @Published private(set) var finishing = false
    private var finishStarted=Date.distantPast
    private var finishResult="已停止"
    private var finishFailure:String?
    private var finishRestart=false
    private var finishQuietSince: Date?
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
    @Published private(set) var speakerSplit=false
    @Published var preferParallel=false { didSet { UserDefaults.standard.set(preferParallel,forKey:"v31.preferParallel") } }
    @Published private(set) var alternateChannel=0
    var speakerParallel:Bool { speakerSplit && preferParallel && splitSupported }
    var speakerAlternating:Bool { mode == .speaker && speakerSplit && !speakerParallel }
    var alternateRouteLabel:String { alternateChannel == 0 ? "耳机收听 · 外放译文等待中" : "手机正在外放 · 耳机译文排队" }

    @Published var splitContinuous=false { didSet { UserDefaults.standard.set(splitContinuous,forKey:"v31.splitContinuous") } }
    @Published private(set) var speakerEchoActive=false
    var splitSupported:Bool { AudioIO.splitSupported }
    var speakerListeningLabel:String {
        if speakerAlternating { return alternateChannel == 0 ? "自动交替输出，耳机收听时正常收音" : (speakerEchoActive ? "外放时尝试持续收音，耳机译文暂存" : "防回声暂停收音；外放后自动恢复耳机") }
        if speakerParallel { return splitContinuous ? "边播边听（实验，依赖 Gemini 回声抑制）" : "外放时暂停收音以防回声，耳机播译文不中断收音" }
        return speakerEchoActive ? "系统回声消除已启用 · 尝试边播边听" : "外放时暂停收音以防回声，请轮流说话"
    }
    func chooseSpeakerSplit(_ enabled:Bool) {
        guard mode == .speaker, !busy,!paused,!finishing,enabled != speakerSplit else { return }
        let wasActive=active
        if wasActive { stop("正在切换输出") }
        speakerSplit=enabled
        if wasActive { launch() }
    }
    private func gateSpeakerInput() -> Bool {
        guard mode == .speaker else { return false }
        if speakerAlternating {
            return alternateChannel == 1 && !audio.echoCancellationActive && audio.output.recentlyAudible(tailMs:450,channel:1)
        }
        if speakerParallel {
            return !splitContinuous && audio.output.recentlyAudible(tailMs:450,channel:1)
        }
        return !audio.echoCancellationActive && audio.output.recentlyAudible(tailMs:450)
    }

    private var speakerMutedFrames = 0
    let audio = AudioIO()
    let media = MediaInput()
    private var sessions: [Int: LiveSession] = [:]
    private var sessionTargets: [Int: Language] = [:]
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
        left = Language(rawValue: defaults.string(forKey:"v2.left") ?? "") ?? Language.systemDefault
        right = Language(rawValue: defaults.string(forKey:"v2.right") ?? "") ?? .english
        autoPeer = defaults.object(forKey:"v31.autoPeer") as? Bool ?? true
        splitContinuous=defaults.bool(forKey:"v31.splitContinuous")
        preferParallel=defaults.bool(forKey:"v31.preferParallel")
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
        guard value != mode,!busy,!paused,!finishing else { return }
        manualScene=true
        if value == .speaker, mode != .speaker {
            speakerSplit = audio.anyHeadphone
            if speakerSplit && active { stop("正在建立独立双路输出");mode=value;launch();return }
        }
        if active {
            guard mode.dialog,value.dialog else { return }
            if mode == .speaker && speakerSplit { stop("正在切换耳机输出");speakerSplit=false;mode=value;launch();return }
            switchDialogOutput(to:value)
        } else { mode=value }
    }
    private func switchDialogOutput(to desired:Mode) {
        let previous=mode
        speakerSplit=false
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
            speakerEchoActive=audio.echoCancellationActive
            route=audio.routeLabel;headphonesDetected=audio.anyHeadphone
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
        if !(active && speakerAlternating && alternateChannel == 1) { headphonesDetected=audio.anyHeadphone }
        if !active && !busy && !paused && !diagnostics && !manualScene && mode.dialog {
            let recommended:Mode = headphonesDetected ? .conversation : .speaker
            if mode != recommended { mode=recommended }
        }
    }
    func applyControls() {
        let mediaMode = !mode.dialog
        audio.output.selectPlaybackChannel(speakerAlternating ? alternateChannel : nil)
        let selected = Self.channels(for: mode, direction: direction)
        audio.output.controls(l: Float(leftGain), r: Float(rightGain), swap: mode == .conversation && swapped,
            left: selected.contains(0), right: selected.contains(1),
            mono: mediaMode || (mode == .speaker && !speakerParallel) || (mode == .conversation && mono))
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
        stop(); retries = 0; detectedPeer=nil; detector=PeerLanguageDetector(); input = CaptionTrack(); translatedLeft = CaptionTrack(); translatedRight = CaptionTrack()
        launch()
    }
    func resume() { guard paused else { return }; stop(); retries = 0; launch() }
    static func initialTargets(mode:Mode,direction:Direction,own:Language,manualPeer:Language,automatic:Bool,detected:Language?) -> [(Int,Language)] {
        let requested=channels(for:mode,direction:direction)
        guard mode.dialog,automatic else { return requested.map { ($0,$0 == 0 ? own : manualPeer) } }
        if let peer=detected,!peer.sameSpokenLanguage(as:own) { return requested.map { ($0,$0 == 0 ? own : peer) } }
        // Start both requested directions, using the visible fallback until
        // detection confirms the peer. Right-only still needs an input detector.
        let provisional=provisionalPeer(own:own,preferred:manualPeer)
        return [(0,own)] + (requested.contains(1) ? [(1,provisional)] : [])
    }
    private func observePeer(code:String?,text:String,epoch:UUID) {
        guard generation == epoch,active,!finishing,mode.dialog,autoPeer,detectedPeer == nil else { return }
        guard let detected=detector.observe(code:code,text:text,own:left) else { return }
        detectedPeer=detected
        guard Self.channels(for:mode,direction:direction).contains(1) else { return }
        // A detected match needs no reconnect. A different language requires a
        // new Gemini setup: do not let old-target PCM leak into the new session.
        if sessionTargets[1]?.sameSpokenLanguage(as:detected) == true { status="双向翻译就绪";return }
        guard let key=KeyStore.get() else { stop("API Key 不可用，请重新设置");return }
        peerConnecting=true
        sessions.removeValue(forKey:1)?.stop()
        audio.output.clear(channel:1)
        translatedRight=CaptionTrack()
        let session=makeSession(channel:1,primary:false,epoch:epoch)
        sessions[1]=session;sessionTargets[1]=detected
        if !traceChannels.contains(1) { traceChannels.append(1) }
        peerTask=Task { [weak self] in
            guard let self=self else { return }
            do {
                try await session.connect(key:key,lang:detected,direct:self.direct,fastPhrases:false)
                guard self.generation == epoch,!Task.isCancelled,!self.finishing else { session.stop();return }
                self.peerConnecting=false
                self.status="双向翻译就绪"
            } catch {
                guard self.generation == epoch,!Task.isCancelled,!self.finishing else { return }
                self.stop("识别到 "+detected.label+"，但反向连接失败："+self.safe(error))
            }
        }
    }
    private func makeSession(channel:Int,primary:Bool,epoch:UUID) -> LiveSession {
        let session=LiveSession()
        session.onPCM = { [weak self, weak session] pcm in
            guard let self=self,let session=session,self.sessions[channel] === session,self.generation == epoch,self.active else { return }
            guard Self.channels(for:self.mode,direction:self.direction).contains(channel) else { return }
            self.trace.noteReceived(channel,DispatchTime.now().uptimeNanoseconds)
            self.audio.output.enqueue(pcm,channel:channel,suppressQuiet:self.mode == .speaker)
            if !self.finishing && !self.status.contains("正在播放译文") { self.status="正在播放译文" }
        }
        session.onFirstVoicedSent = { [weak self, weak session] time in
            guard let self=self,let session=session,self.sessions[channel] === session,self.generation == epoch else { return }
            self.trace.noteSent(channel,time)
        }
        session.onInterrupted = { [weak self, weak session] in
            guard let self=self,let session=session,self.sessions[channel] === session,self.generation == epoch else { return }
            self.audio.output.noteInterruption(channel)
        }
        session.onTranscript = { [weak self, weak session] a,b in
            guard let self=self,let session=session,self.sessions[channel] === session,self.generation == epoch else { return }
            if primary { self.input.append(a) }
            if channel == 0 { self.translatedLeft.append(b) } else { self.translatedRight.append(b) }
        }
        if channel == 0 {
            session.onInputLanguage = { [weak self, weak session] code,text in
                guard let self=self,let session=session,self.sessions[channel] === session else { return }
                self.observePeer(code:code,text:text,epoch:epoch)
            }
        }
        session.onTurnBoundary = { [weak self, weak session] in
            guard let self=self,let session=session,self.sessions[channel] === session,self.generation == epoch else { return }
            if primary { self.input.flush() }
            if channel == 0 { self.translatedLeft.flush() } else { self.translatedRight.flush() }
        }
        session.onGoAway = { [weak self, weak session] in
            guard let self=self,let session=session,self.sessions[channel] === session,self.generation == epoch,!self.finishing else { return }
            if self.active { self.beginFinish("服务端要求轮换",restart:self.mode != .external) }
            else { self.connectionLost("服务端要求轮换",retry:true) }
        }
        session.onClosed = { [weak self, weak session] reason,retry in
            guard let self=self,let session=session,self.sessions[channel] === session,self.generation == epoch else { return }
            if self.finishing { self.finishFailure=reason;if !retry { self.finishRestart=false };return }
            self.connectionLost(reason,retry:retry)
        }
        return session
    }
    private func launch() {
        guard let key = KeyStore.get() else { status = "请先保存 API Key"; return }
        guard !mode.dialog || autoPeer || !left.sameSpokenLanguage(as:right) else { status = "请选择两种不同语言"; return }
        guard mode != .conversation || !mono || direction != .both else { status = "双耳同声降级请先选择一个翻译方向"; return }
        guard mode != .media || media.loaded else { status = "请选择本地音视频"; return }
        let epoch = generation
        busy = true; paused = false; status = "正在连接 Gemini Live..."
        let isMedia = mode == .media
        let isExternal = mode == .external
        let isSpeaker = mode == .speaker
        let useSplit = isSpeaker && speakerParallel
        let useAlternate = isSpeaker && speakerAlternating
        alternateChannel=0
        self.audio.output.selectPlaybackChannel(useAlternate ? 0 : nil)
        let config = Self.initialTargets(mode:mode,direction:direction,own:left,manualPeer:right,automatic:autoPeer,detected:detectedPeer)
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
                    let session = self.makeSession(channel:channel,primary:config.first?.0 == channel,epoch:epoch)
                    self.sessions[channel] = session;self.sessionTargets[channel]=language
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
                    speaker:isSpeaker && !useAlternate,external:isExternal,catchUp:self.catchUp,requireHeadphones:self.mode == .conversation || useAlternate,split:useSplit,alternate:useAlternate)
                self.speakerEchoActive=self.audio.echoCancellationActive
                self.applyControls()
                self.audio.output.resetTiming()
                self.traceEngaged = true
                if isMedia { try self.media.begin() }
                self.route = self.audio.routeLabel; self.headphonesDetected = self.audio.anyHeadphone; self.mediaHeadphones = (isMedia || isExternal) && self.audio.externalOutput
                self.privateHeadphones = self.mode == .conversation && self.audio.externalOutput
                self.active = true; self.busy = false
                self.broadcastReady = isExternal; self.broadcastStarted = false
                self.status = isExternal ? "已连接，请点击系统广播按钮" : "真实音频传输中；等待译文"
                self.tickTask = Task { [weak self] in guard let self = self else { return }; await self.pump(epoch: epoch, isMedia: isMedia, isExternal: isExternal) }
                let rotateAfter: UInt64 = self.direct ? 55 * 60 : 28 * 60
                self.rotation = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: rotateAfter * 1_000_000_000)
                    guard let self = self,!Task.isCancelled,self.generation == epoch else { return }
                    self.beginFinish(isExternal ? "系统广播会话到期，请重新开启" : "会话到期，正在重连",restart:!isExternal)
                }
            } catch {
                guard self.generation == epoch else { return }
                self.stop(self.safe(error))
            }
        }
    }
    // Compatibility route: private and public PCM stay in separate queues;
    // never release private PCM until the headphone route has been verified.
    private func advanceAlternate() throws -> Bool {
        guard speakerAlternating else { return false }
        let session=AVAudioSession.sharedInstance()
        let expectedRoute = alternateChannel == 0 ? audio.externalOutput : session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
        guard expectedRoute else { audio.output.allowRendering(false);throw LiveIssue.message("交替输出设备已改变，停止以免误播") }
        let tail=UInt64(max(450,(session.outputLatency+0.25)*1000))
        let next=AlternatingOutputPolicy.next(current:alternateChannel,queued:audio.output.snapshot().queued,
            recentlyAudible:audio.output.recentlyAudible(tailMs:tail,channel:alternateChannel),finishing:finishing)
        guard next != alternateChannel else { return false }
        audio.output.allowRendering(false)
        // Flush only captured PCM while an echo-safe route was active.
        let gated=gateSpeakerInput()
        if !finishing {
            for pcm in audio.stopCapture() {
                let payload=gated ? Data(repeating:0,count:pcm.count) : pcm
                for live in sessions.values { live.send(payload,voiced:!gated && pcm.contains(where:{$0 != 0})) }
            }
        }
        alternateChannel=next
        audio.output.selectPlaybackChannel(next)
        try audio.start(microphone:true,requireStereo:false,speaker:next == 1,
            requireHeadphones:next == 0,preserveOutput:true,preferEcho:!finishing,captureEnabled:!finishing,alternate:true)
        speakerEchoActive=audio.echoCancellationActive
        route=audio.routeLabel
        applyControls()
        if !finishing { status=next == 1 ? "外放正在播放，耳机译文暂存" : "已切回耳机" }
        return true
    }
    private func pump(epoch: UUID, isMedia: Bool, isExternal: Bool) async {
        var lastSignal = Date()
        let externalDeadline = Date().addingTimeInterval(90)
        var lastRateUpdate = Date.distantPast
        var lastMicFrame = Date()
        var micRestarted = false
        var receivedVoice = false
        var observedMicGraph=audio.captureGeneration
        var digitalSilence=DigitalSilenceWatchdog()
        while !Task.isCancelled, generation == epoch, active {
            if finishing {
                do { _=try advanceAlternate() } catch { stop(safe(error));return }
                if Date().timeIntervalSince(lastTraceUpdate)>=0.5 { refreshTrace() }
                if finishReady() { return }
                try? await Task.sleep(nanoseconds:100_000_000)
                continue
            }
            do {
                _=try advanceAlternate()
                if observedMicGraph != audio.captureGeneration {
                    observedMicGraph=audio.captureGeneration
                    lastMicFrame=Date();micRestarted=false;digitalSilence.reset()
                }
                if mode == .speaker && speakerParallel && !audio.splitValid { stop("独立音频路由已改变，已停止以免误播");return }
                let data: [Data]
                if isExternal {
                    let bs = broadcast.snapshot()
                    if let failure=bs.failure { stop(failure); return }
                    if bs.ended { beginFinish("系统广播已结束"); continue }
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
                                        speaker:mode == .speaker && (!speakerAlternating || alternateChannel == 1),catchUp:catchUp,
                                        requireHeadphones:mode == .conversation || (speakerAlternating && alternateChannel == 0),preserveOutput:true,split:mode == .speaker && speakerParallel,preferEcho:false,alternate:speakerAlternating)
                        speakerEchoActive=audio.echoCancellationActive
                        lastMicFrame=Date();observedMicGraph=audio.captureGeneration;digitalSilence.reset();applyControls()
                    }
                }
                if isMedia { let t = media.player.currentTime().seconds; if t.isFinite { mediaPosition=t } }
                var energy: Double = 0; var sampleCount = 0
                let gate = gateSpeakerInput()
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
                if gate { digitalSilence.reset();inputLevel=0; lastSignal=Date() }
                else if sampleCount > 0 {
                    inputLevel = min(1,sqrt(energy/Double(sampleCount))*4)
                    if inputLevel > 0.003 { lastSignal = Date() }
                    // Unlike receivedVoice, the watchdog follows the current
                    // capture graph and remains armed after earlier good speech.
                    if mode == .speaker && audio.echoCancellationActive && !micRestarted &&
                        digitalSilence.observe(frames:sampleCount,hasNonzeroPCM:energy>0,intentionallyMuted:false) {
                        micRestarted=true
                        status="回声消除收音未检测到声音，切换至兼容麦克风"
                        try audio.start(microphone:true,requireStereo:false,speaker:!speakerAlternating || alternateChannel == 1,catchUp:catchUp,requireHeadphones:speakerAlternating && alternateChannel == 0,preserveOutput:true,split:speakerParallel,preferEcho:false,alternate:speakerAlternating)
                        speakerEchoActive=false;lastMicFrame=Date();observedMicGraph=audio.captureGeneration;digitalSilence.reset();applyControls()
                    }
                }
                if !isMedia && !isExternal && !receivedVoice && Date().timeIntervalSince(lastSignal)>6 && !gate {
                    status="麦克风已启动但未检测到有效人声，请靠近手机说话"
                }
                if isMedia && media.ended {
                    beginFinish("播放结束")
                    continue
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
                if Date().timeIntervalSince(lastSignal) > 115 {
                    beginFinish("超过 115 秒未检测到有效音频，已停止");continue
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
        let networkLines = sessions.keys.sorted().compactMap { channel -> String? in
            guard let s=sessions[channel] else { return nil }
            let target=channel == 0 ? "我的译文" : "对方译文"
            return "\(target)（\(sessionTargets[channel]?.label ?? "未知"), \(s.ready ? "已连接" : "连接中")）上行音频 \(s.sentBytes/32000) 秒 · 丢弃输入帧 \(s.droppedInputFrames) · 下行音频 \(s.returnedBytes/48000) 秒"
        }.joined(separator:"\n")
        let base=trace.report(channels:traceChannels,output:snapshot,
                             ioMs:Int(session.ioBufferDuration*1000),routeMs:Int(session.outputLatency*1000))
        let playback="变速引擎报告延迟 \(audio.effectLatencyMs) ms · 当前播放速率 \(String(format:"%.2f",audio.rate))×"
        var details=[base,playback,audio.micReport,audio.output.metrics(),networkLines]
        if mode == .speaker { details.append(speakerListeningLabel);details.append("防回声暂停收音 \(speakerMutedFrames*1000/16000) ms") }
        if mode == .external { details.append(broadcastStats) }
        latencyText=details.joined(separator:"\n")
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
    func pause() { guard !finishing,active || busy else { return }; stop("已暂停"); paused = true }
    func didEnterBackground() { if (active || busy) && (mode != .external || !active) { stop("切到后台，已停止上传音频") } }
    // User-requested normal stop: shut off capture immediately, flush data
    // already accepted during the authorized session, then drain translated PCM.
    // Emergency stop/revoked consent/route loss remain immediate.
    func requestStop() {
        if finishing || !active { stop();return }
        beginFinish("已停止")
    }
    private func beginFinish(_ result:String,restart:Bool=false) {
        guard active,!finishing else { return }
        finishing=true;finishStarted=Date();finishQuietSince=nil;finishResult=result;finishFailure=nil;finishRestart=restart
        rotation?.cancel();rotation=nil
        peerTask?.cancel();peerTask=nil
        if peerConnecting { sessions.removeValue(forKey:1)?.stop();sessionTargets.removeValue(forKey:1);peerConnecting=false }
        let gated=gateSpeakerInput()
        let remaining=audio.stopCapture()
        for pcm in remaining {
            // Speaker echo must not be uploaded even during the final flush.
            let block=gated ? Data(repeating:0,count:pcm.count) : pcm
            let voiced = !gated && pcm.contains(where:{$0 != 0})
            for session in sessions.values { session.send(block,voiced:voiced) }
        }
        if mode == .external {
            // Consume the already received extension PCM, then revoke the local endpoint.
            for pcm in broadcast.drain() { for session in sessions.values { session.send(pcm,voiced:pcm.contains(where:{$0 != 0})) } }
            broadcast.stop();broadcastReady=false;broadcastStarted=false
        }
        media.pause();speakerPlaybackMute=false;inputLevel=0
        for session in sessions.values { session.endInput() }
        // No new mic or media audio is captured after this point.
        status=restart ? "会话即将轮换，正播完剩余译文后重连" : "已停止收音，正在等待并播完剩余译文"
    }
    private func finishReady() -> Bool {
        let now=Date()
        let elapsed=now.timeIntervalSince(finishStarted)
        let ready=sessions.values.allSatisfy { $0.drainState.ready(now:now) }
        let empty=audio.output.snapshot().queued.allSatisfy { $0==0 }
        if ready && empty {
            if finishQuietSince == nil { finishQuietSince=now }
            // A sample leaving the source node is not necessarily audible yet.
            let tail=max(0.6,AVAudioSession.sharedInstance().outputLatency + Double(audio.effectLatencyMs)/1000 + 0.25)
            if let quiet=finishQuietSince,now.timeIntervalSince(quiet)>=tail {
                let unresolved = sessions.values.contains { $0.drainState.unresolvedOutput() }
                let result = finishFailure.map{"结束时连接中断："+$0} ?? (unresolved ? finishResult+"；末句完整性未确认" : finishResult)
                completeFinish(result);return true
            }
        } else { finishQuietSince=nil }
        if elapsed>=25 {
            completeFinish(finishFailure.map{"尾段接收失败："+$0} ?? "等待尾段超时，已停止；译文可能不完整")
            return true
        }
        return false
    }
    private func completeFinish(_ message:String) {
        let reconnect=finishRestart
        stop(message)
        if reconnect { retries=0;launch() }
    }
    func stop(_ message: String = "已停止") {
        refreshTrace(final:true); traceEngaged=false
        generation = UUID()
        active = false; busy = false; paused = false; diagnostics = false; finishing=false;finishRestart=false
        input.flush();translatedLeft.flush();translatedRight.flush()
        connectTask?.cancel(); connectTask = nil; tickTask?.cancel(); tickTask=nil
        rotation?.cancel(); rotation=nil; diagnosticTask?.cancel(); diagnosticTask=nil
        peerTask?.cancel();peerTask=nil;peerConnecting=false
        for s in sessions.values { s.stop() }; sessions.removeAll();sessionTargets.removeAll()
        broadcast.stop(); broadcastReady=false; broadcastStarted=false; playbackRate=1
        media.pause(); audio.stop(); audio.output.selectPlaybackChannel(nil);alternateChannel=0;inputLevel = 0; speakerPlaybackMute=false;speakerEchoActive=false
        status=message
    }
    private func routeChanged() {
        updateRouteRecommendation()
        if active && mode == .conversation && (!audio.builtInMic || (!mono && !audio.stereoHeadphones) || (privateHeadphones && !audio.externalOutput)) {
            stop("耳机或内置麦克风路由已变化；请重新连接后开始")
        }
        if active && !mode.dialog && mediaHeadphones && !audio.externalOutput { stop("媒体耳机已断开，已停止输出和上传") }
        if active && mode == .speaker && speakerParallel && !audio.splitValid { audio.output.allowRendering(false);stop("耳机或双路映射已改变，已停止以避免误播") }
        if active && speakerAlternating && alternateChannel == 0 && !audio.externalOutput { audio.output.allowRendering(false);stop("耳机输出失效，已停止以免误播") }
        if active && mode == .speaker && (!speakerAlternating || alternateChannel == 1) && !AVAudioSession.sharedInstance().currentRoute.outputs.contains(where:{$0.portType == .builtInSpeaker}) { stop("扬声器路由失效，请重新开始") }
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

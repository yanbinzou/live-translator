import Foundation
import AVFoundation
import UIKit
import Accelerate

final class MicCapture {
    private let converter: AVAudioConverter
    private let target: AVAudioFormat
    private let lock = NSLock()
    private var framer = PCMFramer()
    private var pending: [Data] = []
    private var active = true
    private var taps = 0, converted = 0, failures = 0, dropped = 0
    init?(input: AVAudioFormat) {
        guard let dest = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let conversion = AVAudioConverter(from: input, to: dest) else { return nil }
        target = dest; converter = conversion
    }
    func feed(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); taps += 1; lock.unlock()
        guard buffer.frameLength > 0,buffer.format.sampleRate > 0, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(ceil(Double(buffer.frameLength)*16000/buffer.format.sampleRate)+64)) else { lock.lock(); failures += 1; lock.unlock(); return }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return buffer
        }
        guard error == nil, status != .error, let ptr = out.int16ChannelData?[0], out.frameLength > 0 else { lock.lock(); failures += 1; lock.unlock(); return }
        let data = Data(bytes: ptr, count: Int(out.frameLength)*2)
        lock.lock(); defer { lock.unlock() }
        guard active else { return }; converted += Int(out.frameLength)
        for block in framer.append(data) {
            if pending.count >= 10 { pending.removeFirst(); dropped += 1 }
            pending.append(block)
        }
    }
    func report() -> String {
        lock.lock(); defer { lock.unlock() }
        return "麦克风回调 \(taps) · 已转换 \(converted*1000/16000) ms · 转换无数据/失败 \(failures) · 输入积压丢帧 \(dropped)"
    }
    func drain() -> [Data] {
        lock.lock(); defer { lock.unlock() }
        let blocks = pending; pending.removeAll(keepingCapacity: true); return blocks
    }
    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        active = false; pending.removeAll(); framer = PCMFramer()
    }
}

@MainActor final class AudioIO {
    let output = StereoQueue()
    private var engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private var timePitch: AVAudioUnitTimePitch?
    private(set) var rate: Float = 1
    var effectLatencyMs: Int { Int((timePitch?.latency ?? 0)*1000) }
    private var mic: MicCapture?
    var micActive: Bool { mic != nil }
    var micReport: String { mic?.report() ?? "麦克风未启用" }
    var routeLabel: String {
        let session = AVAudioSession.sharedInstance()
        return session.currentRoute.outputs.map { $0.portName }.joined(separator: ", ") + " / \(session.outputNumberOfChannels)ch"
    }
    var externalOutput: Bool {
        let routes = AVAudioSession.sharedInstance().currentRoute.outputs
        return !routes.isEmpty && routes.allSatisfy { $0.portType == .bluetoothA2DP || $0.portType == .headphones || $0.portType == .usbAudio }
    }
    var stereoHeadphones: Bool {
        AVAudioSession.sharedInstance().outputNumberOfChannels >= 2 && externalOutput && !UIAccessibility.isMonoAudioEnabled
    }
    var builtInMic: Bool { AVAudioSession.sharedInstance().currentRoute.inputs.contains { $0.portType == .builtInMic } }
    func start(microphone: Bool, requireStereo: Bool, speaker: Bool = false, external: Bool = false, catchUp: Bool = false, requireHeadphones: Bool = false, preserveOutput: Bool = false) throws {
        stop(clearOutput:!preserveOutput)
        let session = AVAudioSession.sharedInstance()
        if microphone {
            if speaker {
                // Reuse the known-working raw microphone capture path.
                // Speaker echo is prevented by the app's half-duplex playback gate.
                try session.setCategory(.playAndRecord, mode:.default, options:[.defaultToSpeaker])
            } else {
                try session.setCategory(.playAndRecord, mode:.default, options:[.allowBluetoothA2DP])
            }
        } else {
            try session.setCategory(.playback, mode:.default, options:external ? [.mixWithOthers] : [])
        }
        // This is a preference, not a guaranteed Bluetooth latency. Unsupported routes keep their defaults.
        try? session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)
        if microphone, let input = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try session.setPreferredInput(input)
        }
        if speaker { try session.overrideOutputAudioPort(.speaker) }
        else if microphone { try? session.overrideOutputAudioPort(.none) }
        if requireStereo && session.maximumOutputNumberOfChannels >= 2 {
            try? session.setPreferredOutputNumberOfChannels(2)
        }
        if requireStereo && !stereoHeadphones { stop(clearOutput:!preserveOutput); throw LiveIssue.message("未检测到双声道耳机；请连接立体声耳机或选择双耳同声") }
        if microphone && !builtInMic { stop(clearOutput:!preserveOutput); throw LiveIssue.message("手机内置麦克风不可用，请断开耳机麦克风通话模式") }
        if requireHeadphones && !externalOutput { stop(clearOutput:!preserveOutput); throw LiveIssue.message("未检测到耳机输出，请在控制中心选择耳机") }
        let outputChannels: AVAudioChannelCount = speaker || external || !microphone && !requireStereo ? 1 : 2
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: outputChannels) else {
            throw LiveIssue.message("译音输出格式初始化失败")
        }
        let node = Self.makeSource(output:output, format:format)
        source = node
        engine.attach(node)
        // Optional time stretching is kept off the speaker/voice-processing and broadcast paths.
        if catchUp && !speaker && !external && outputChannels == 2 {
            let pitch = AVAudioUnitTimePitch()
            pitch.pitch = 0; pitch.rate = 1
            timePitch = pitch; engine.attach(pitch)
            engine.connect(node,to:pitch,format:format)
            engine.connect(pitch,to:engine.mainMixerNode,format:format)
        } else { engine.connect(node, to: engine.mainMixerNode, format: format) }
        if microphone {
            let input = engine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0, let capture = MicCapture(input: inputFormat) else {
                stop(clearOutput:!preserveOutput); throw LiveIssue.message("麦克风 PCM 转换初始化失败")
            }
            mic = capture
            input.installTap(onBus: 0, bufferSize: 512, format: inputFormat) { buffer, _ in capture.feed(buffer) }
        }
        do { engine.prepare(); try engine.start() }
        catch { stop(clearOutput:!preserveOutput); throw LiveIssue.message("音频引擎启动失败") }
        if requireStereo && !stereoHeadphones { stop(clearOutput:!preserveOutput); throw LiveIssue.message("当前输出退化为非立体声") }
        if microphone && !builtInMic { stop(clearOutput:!preserveOutput); throw LiveIssue.message("内置麦克风路由切换失败") }
        if speaker && !session.currentRoute.outputs.contains(where:{$0.portType == .builtInSpeaker}) {
            stop(clearOutput:!preserveOutput); throw LiveIssue.message("系统未将声音路由到扬声器")
        }
        if requireHeadphones && !externalOutput { stop(clearOutput:!preserveOutput); throw LiveIssue.message("耳机输出路由失效") }
    }
    static func makeSource(output ring:StereoQueue, format:AVAudioFormat) -> AVAudioSourceNode {
        let outputChannels = format.channelCount
        let node = AVAudioSourceNode(format: format) { _, _, frames, buffers in
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            if outputChannels == 1, list.count == 1,
               let dest = list[0].mData?.assumingMemoryBound(to: Float.self) {
                ring.renderMono(dest,frames:Int(frames))
                return noErr
            }
            guard list.count == 2, let l = list[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = list[1].mData?.assumingMemoryBound(to: Float.self) else {
                for b in list { if let ptr = b.mData { memset(ptr,0,Int(b.mDataByteSize)) } }
                return noErr
            }
            ring.render(left: l, right: r, frames: Int(frames))
            return noErr
        }
        return node
    }
    func drain() -> [Data] { mic?.drain() ?? [] }
    func updateRate(enabled: Bool, queued: [Int]) {
        guard let pitch = timePitch else { rate = 1; return }
        rate = CatchUpRate.next(current:rate,queuedSamples:queued,enabled:enabled)
        pitch.rate = rate
    }
    func stop(clearOutput: Bool = true) {
        if let capture = mic { capture.invalidate(); engine.inputNode.removeTap(onBus: 0); mic = nil }
        engine.stop()
        if let source = source { engine.detach(source); self.source = nil }
        if let pitch = timePitch { engine.detach(pitch); timePitch = nil }; rate = 1
        if clearOutput { output.clear() }
        engine = AVAudioEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    func diagnostic(channel: Int) {
        // Explicit channel-identification test in the product specification.
        let frames = 24000/2
        var tone = Data(capacity: frames*2)
        let frequency = channel == 0 ? 440.0 : 660.0
        for i in 0..<frames {
            let edge = min(1.0,Double(min(i,frames-1-i))/480.0)
            let sample = Int16(4000*sin(2*Double.pi*frequency*Double(i)/24000)*edge).littleEndian
            withUnsafeBytes(of: sample) { tone.append(contentsOf: $0) }
        }
        output.enqueue(tone, channel: channel)
    }
}

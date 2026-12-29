import Foundation
import AVFoundation
import UIKit
import Accelerate
import AudioToolbox

final class MicCapture {
    private var converter: AVAudioConverter?
    private let conversionLock = NSLock()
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
        // Reevaluate format against the actual tap buffer; route changes may
        // otherwise leave an old converter accepting no data.
        conversionLock.lock(); defer { conversionLock.unlock() }
        lock.lock(); taps += 1; let enabled=active; lock.unlock()
        guard enabled else { return }
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { lock.lock(); failures += 1; lock.unlock(); return }
        let out: AVAudioPCMBuffer
        if buffer.format == target { out=buffer }
        else {
            if converter?.inputFormat != buffer.format {
                converter=AVAudioConverter(from:buffer.format,to:target)
            }
            guard let converter=converter,let convertedBuffer=AVAudioPCMBuffer(
                pcmFormat:target,frameCapacity:AVAudioFrameCount(ceil(Double(buffer.frameLength)*16000/buffer.format.sampleRate)+1024)
            ) else { lock.lock(); failures += 1; lock.unlock(); return }
            var supplied=false
            var error:NSError?
            let result=converter.convert(to:convertedBuffer,error:&error) { _,state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied=true;state.pointee = .haveData;return buffer
            }
            guard error == nil,result != .error,convertedBuffer.frameLength > 0 else {
                lock.lock(); failures += 1; lock.unlock(); return
            }
            out=convertedBuffer
        }
        guard let ptr=out.int16ChannelData?[0],out.frameLength>0 else { lock.lock(); failures += 1; lock.unlock(); return }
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
    func finishCapture() -> [Data] {
        lock.lock(); defer { lock.unlock() }
        active=false
        var blocks=pending;pending.removeAll()
        let tail=framer.finish()
        if !tail.isEmpty { blocks.append(tail) }
        return blocks
    }
    func invalidate() { _ = finishCapture() }
}

// Hardware port order is the global channel order documented by Apple.
struct SplitRouteMap {
    static func output(_ ports:[(speaker:Bool,headphone:Bool,channels:Int)],total:Int) -> [Int32]? {
        guard total>0,total<=32,ports.count==2,ports.filter({$0.speaker}).count==1,
              ports.filter({$0.headphone}).count==1,
              ports.allSatisfy({$0.channels>0 && $0.speaker != $0.headphone}),
              ports.reduce(0,{$0+$1.channels})==total else { return nil }
        // Stream 0 = user's private translation; stream 1 = public translation.
        return ports.flatMap { Array(repeating:Int32($0.speaker ? 1 : 0),count:$0.channels) }
    }
}

// Only exact digital silence counts, not quiet but nonzero PCM. Each graph
// gets one bounded recovery; deliberate echo gating must not accumulate silence.
struct DigitalSilenceWatchdog {
    private var zeroFrames = 0
    mutating func reset() { zeroFrames=0 }
    mutating func observe(frames:Int, hasNonzeroPCM:Bool, intentionallyMuted:Bool) -> Bool {
        if intentionallyMuted || hasNonzeroPCM { reset(); return false }
        guard frames>0 else { return false } // missing PCM has a separate watchdog
        zeroFrames=min(128001,zeroFrames+frames)
        return zeroFrames>128000 // 8 s at negotiated 16 kHz PCM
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
    private var priorMicReport:String?
    private(set) var echoCancellationActive=false
    private(set) var captureGeneration=UUID()
    private var splitSignature:String?
    private var splitMap:[Int32]?
    static var splitSupported:Bool { if #available(iOS 26.2, *) { return true };return false }
    static func isHeadphone(_ port:AVAudioSession.Port) -> Bool {
        [.headphones,.bluetoothA2DP,.bluetoothHFP,.bluetoothLE,.usbAudio].contains(port)
    }
    var anyHeadphone:Bool { AVAudioSession.sharedInstance().currentRoute.outputs.contains { Self.isHeadphone($0.portType) } }
    private var routeSignature:String {
        AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.uid + ":" + String($0.channels?.count ?? 0) }.joined(separator:"|")
    }
    var splitValid:Bool {
        guard let signature=splitSignature,let expected=splitMap,signature==routeSignature,
              let unit=engine.outputNode.audioUnit else { return false }
        var readback=Array(repeating:Int32(-1),count:expected.count)
        var size=UInt32(readback.count*MemoryLayout<Int32>.size)
        let result=readback.withUnsafeMutableBytes { bytes in
            AudioUnitGetProperty(unit,kAudioOutputUnitProperty_ChannelMap,kAudioUnitScope_Output,0,bytes.baseAddress!,&size)
        }
        return result==noErr && size==UInt32(expected.count*MemoryLayout<Int32>.size) && readback==expected
    }
    var micActive: Bool { mic != nil }
    var micReport: String { mic?.report() ?? priorMicReport ?? "麦克风未启用" }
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
    func start(microphone: Bool, requireStereo: Bool, speaker: Bool = false, external: Bool = false, catchUp: Bool = false, requireHeadphones: Bool = false, preserveOutput: Bool = false, split:Bool=false, preferEcho:Bool=true,captureEnabled:Bool=true, alternate:Bool=false) throws {
        if speaker && !split && preferEcho && captureEnabled {
            do {
                try startGraph(microphone:microphone,requireStereo:requireStereo,speaker:true,external:external,catchUp:catchUp,requireHeadphones:requireHeadphones,preserveOutput:preserveOutput,split:false,voiceProcessing:true,captureEnabled:captureEnabled,alternate:alternate)
                return
            } catch {
                // Restore the proven raw microphone path when AEC cannot start.
                stop(clearOutput:!preserveOutput)
            }
        }
        try startGraph(microphone:microphone,requireStereo:requireStereo,speaker:speaker,external:external,catchUp:catchUp,requireHeadphones:requireHeadphones,preserveOutput:preserveOutput,split:split,voiceProcessing:false,captureEnabled:captureEnabled,alternate:alternate)
    }
    private func startGraph(microphone:Bool,requireStereo:Bool,speaker:Bool,external:Bool,catchUp:Bool,requireHeadphones:Bool,preserveOutput:Bool,split:Bool,voiceProcessing:Bool,captureEnabled:Bool,alternate:Bool) throws {
        stop(clearOutput:!preserveOutput)
        priorMicReport=nil
        output.allowRendering(false)
        let session = AVAudioSession.sharedInstance()
        if microphone {
            if split {
                guard #available(iOS 26.2, *) else { throw LiveIssue.message("耳机与扬声器独立分流需要 iOS 26.2 或以上") }
                try session.setCategory(.multiRoute,mode:.dualRoute,options:[.allowBluetoothHFP])
            } else if speaker {
                try session.setCategory(.playAndRecord,mode:voiceProcessing ? .voiceChat : .default,options:alternate ? [.allowBluetoothA2DP] : [.defaultToSpeaker])
            } else {
                try session.setCategory(.playAndRecord, mode:.default, options:[.allowBluetoothA2DP])
            }
        } else {
            try session.setCategory(.playback, mode:.default, options:external ? [.mixWithOthers] : [])
        }
        // This is a preference, not a guaranteed Bluetooth latency. Unsupported routes keep their defaults.
        try? session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)
        if microphone, !split, let input = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try session.setPreferredInput(input)
        }
        if speaker && !split { try session.overrideOutputAudioPort(.speaker) }
        else if microphone && !split { try? session.overrideOutputAudioPort(.none) }
        if requireStereo && session.maximumOutputNumberOfChannels >= 2 {
            try? session.setPreferredOutputNumberOfChannels(2)
        }
        if requireStereo && !stereoHeadphones { stop(clearOutput:!preserveOutput); throw LiveIssue.message("未检测到双声道耳机；请连接立体声耳机或选择双耳同声") }
        if microphone && !builtInMic { stop(clearOutput:!preserveOutput); throw LiveIssue.message("手机内置麦克风不可用，请断开耳机麦克风通话模式") }
        if requireHeadphones && !externalOutput { stop(clearOutput:!preserveOutput); throw LiveIssue.message("未检测到耳机输出，请在控制中心选择耳机") }
        if voiceProcessing {
            // Enable before reading or connecting either I/O node's formats.
            try engine.inputNode.setVoiceProcessingEnabled(true)
            echoCancellationActive=engine.inputNode.isVoiceProcessingEnabled
            if !echoCancellationActive { throw LiveIssue.message("系统回声消除未启用") }
        }
        let outputChannels: AVAudioChannelCount = (speaker && !split) || external || !microphone && !requireStereo ? 1 : 2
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
        if split {
            // Connect a two-channel client stream to the mapped output unit.
            let hardware=engine.outputNode.outputFormat(forBus:0)
            guard let client=AVAudioFormat(standardFormatWithSampleRate:hardware.sampleRate,channels:2),
                  let unit=engine.outputNode.audioUnit else { throw LiveIssue.message("无法配置双路音频") }
            engine.connect(engine.mainMixerNode,to:engine.outputNode,format:client)
            let ports=session.currentRoute.outputs.map { (speaker:$0.portType == .builtInSpeaker,headphone:Self.isHeadphone($0.portType),channels:$0.channels?.count ?? 0) }
            guard let map=SplitRouteMap.output(ports,total:session.outputNumberOfChannels) else { throw LiveIssue.message("当前耳机不支持同时独立外放；请选择全部外放或双耳同传") }
            let result=map.withUnsafeBytes { bytes in
                AudioUnitSetProperty(unit,kAudioOutputUnitProperty_ChannelMap,kAudioUnitScope_Output,0,bytes.baseAddress!,UInt32(bytes.count))
            }
            guard result==noErr else { throw LiveIssue.message("系统拒绝双路输出映射（\(result)）") }
            splitSignature=routeSignature;splitMap=map
        }
        if microphone && captureEnabled {
            let input = engine.inputNode
            var inputFormat = input.outputFormat(forBus: 0)
            if split {
                // Do not mix headset and phone microphones; select the actual built-in mic.
                var offset=0;var builtInIndex:Int?
                for port in session.currentRoute.inputs {
                    let count=port.channels?.count ?? 0
                    if port.portType == .builtInMic && count>0 { builtInIndex=offset }
                    offset += count
                }
                guard let index=builtInIndex,let unit=input.audioUnit,
                      let monoFormat=AVAudioFormat(standardFormatWithSampleRate:input.inputFormat(forBus:0).sampleRate,channels:1) else { throw LiveIssue.message("双路模式内置麦克风映射不可用") }
                var inputMap=Int32(index)
                let result=AudioUnitSetProperty(unit,kAudioOutputUnitProperty_ChannelMap,kAudioUnitScope_Input,1,&inputMap,UInt32(MemoryLayout<Int32>.size))
                guard result==noErr else { throw LiveIssue.message("系统拒绝内置麦克风映射") }
                // A route that doesn't expose the requested mapped mono format
                // is not safe to tap with a mismatched format.
                let actual=input.outputFormat(forBus:0)
                guard actual.channelCount==monoFormat.channelCount,actual.sampleRate==monoFormat.sampleRate else { throw LiveIssue.message("系统未提供映射后的单声道麦克风") }
                inputFormat=actual
            }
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
        if split && !splitValid { stop(clearOutput:true);throw LiveIssue.message("双路映射未通过校验，已停止以避免误播") }
        if microphone && captureEnabled { captureGeneration=UUID() }
        output.allowRendering(true)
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
    func stopCapture() -> [Data] {
        guard let capture=mic else { return [] }
        let blocks=capture.finishCapture()
        priorMicReport=capture.report()
        engine.inputNode.removeTap(onBus:0);mic=nil
        return blocks
    }
    func stop(clearOutput: Bool = true) {
        output.allowRendering(false)
        _=stopCapture()
        echoCancellationActive=false;splitSignature=nil;splitMap=nil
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

import XCTest
import AVFoundation
@testable import LiveTranslator

final class ProtocolTests: XCTestCase {
    func testCatchUpRateBoundariesAndRecovery() {
        XCTAssertEqual(CatchUpRate.target(queuedSamples:[2400,0],enabled:true),1)
        XCTAssertGreaterThan(CatchUpRate.target(queuedSamples:[24000,12000],enabled:true),1.05)
        XCTAssertLessThanOrEqual(CatchUpRate.target(queuedSamples:[48000,0],enabled:true),1.2)
        var rate:Float=1
        for _ in 0..<20 { rate=CatchUpRate.next(current:rate,queuedSamples:[48000,0],enabled:true) }
        XCTAssertEqual(rate,1.2,accuracy:0.001)
        for _ in 0..<20 { rate=CatchUpRate.next(current:rate,queuedSamples:[0,0],enabled:true) }
        XCTAssertEqual(rate,1,accuracy:0.001)
    }
    func testBroadcastPacketsAuthenticateAndValidatePCM() {
        let token=UUID().uuidString,pcm=Data(repeating:2,count:3200)
        let packet=CapturePacket.encode(token:token,kind:CapturePacket.pcm,sequence:42,data:pcm)
        let decoded=CapturePacket.decode(packet,token:token)
        XCTAssertEqual(decoded?.sequence,42);XCTAssertEqual(decoded?.data,pcm)
        XCTAssertNil(CapturePacket.decode(packet,token:UUID().uuidString))
        XCTAssertNil(CapturePacket.decode(Data(packet.dropLast()),token:token))
        XCTAssertNotNil(CapturePacket.decode(CapturePacket.encode(token:token,kind:CapturePacket.finish,sequence:42),token:token))
        XCTAssertNil(CapturePacket.decode(CapturePacket.encode(token:token,kind:CapturePacket.heartbeat,sequence:42,data:Data([1])),token:token))
    }
    @MainActor func testSpeakerModeRoutingAndMediaClassification() async {
        XCTAssertTrue(Translator.Mode.conversation.dialog)
        XCTAssertTrue(Translator.Mode.speaker.dialog)
        XCTAssertFalse(Translator.Mode.media.dialog)
        XCTAssertFalse(Translator.Mode.external.dialog)
        let ring=StereoQueue()
        ring.controls(l:1,r:1,swap:false,left:true,right:true,mono:true)
        ring.enqueue(Data([1,0]),channel:0);ring.enqueue(Data([2,0]),channel:1)
        var l=[Float](repeating:0,count:1),r=l
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            ring.render(left:lp.baseAddress!,right:rp.baseAddress!,frames:1)
        }}
        XCTAssertEqual(l,r); XCTAssertEqual(l[0],Float(3)/32768)
    }
    @MainActor func testSpeakerAlwaysConnectsBothDirections() async {
        for direction in Translator.Direction.allCases {
            XCTAssertEqual(Translator.channels(for:.speaker,direction:direction),[0,1])
            XCTAssertEqual(Translator.channels(for:.external,direction:direction),[0])
        }
        XCTAssertEqual(Translator.channels(for:.conversation,direction:.left),[0])
        XCTAssertEqual(Translator.channels(for:.conversation,direction:.right),[1])
    }
    func testMonoOutputAndEchoGuardUsesActualAudibleSamples() {
        let ring=StereoQueue()
        ring.controls(l:1,r:1,swap:false,left:true,right:true,mono:true)
        ring.enqueue(Data([0,0]),channel:0)
        var samples=[Float](repeating:0,count:1)
        samples.withUnsafeMutableBufferPointer { ring.renderMono($0.baseAddress!,frames:1) }
        XCTAssertFalse(ring.recentlyAudible())
        XCTAssertNil(ring.snapshot().firstRender[0])
        ring.enqueue(Data([232,3]),channel:1)
        ring.noteInterruption(1)
        XCTAssertEqual(ring.snapshot().queued,[0,1]) // interruption does not discard received translation PCM
        samples.withUnsafeMutableBufferPointer { ring.renderMono($0.baseAddress!,frames:1) }
        XCTAssertEqual(samples[0],Float(1000)/32768,accuracy:0.00001)
        XCTAssertTrue(ring.recentlyAudible())
        XCTAssertFalse(ring.recentlyAudible(now:DispatchTime.now().uptimeNanoseconds+1_000_000_000))
    }
    @MainActor func testSpeakerAudioSourceActualAVAudioEngineRender() async throws {
        let ring=StereoQueue()
        let frameCount:AVAudioFrameCount=512
        let fmt=AVAudioFormat(standardFormatWithSampleRate:24000,channels:1)!
        let engine=AVAudioEngine()
        let source=AudioIO.makeSource(output:ring,format:fmt)
        engine.attach(source)
        engine.connect(source,to:engine.mainMixerNode,format:fmt)
        try engine.enableManualRenderingMode(.offline,format:fmt,maximumFrameCount:frameCount)
        defer { engine.stop(); engine.disableManualRenderingMode() }
        ring.controls(l:1,r:1,swap:false,left:true,right:true,mono:true)
        ring.enqueue(Data(repeating:0,count:1024),channel:0)
        var pcm=Data()
        for _ in 0..<4096 { pcm.append(contentsOf:[232,3]) }
        ring.enqueue(pcm,channel:1)
        try engine.start()
        let output=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:frameCount)!
        var peak:Float=0
        for _ in 0..<5 {
            let status=try engine.renderOffline(frameCount,to:output)
            if status == .success,let ptr=output.floatChannelData?[0] {
                for i in 0..<Int(output.frameLength) { peak=max(peak,abs(ptr[i])) }
            }
        }
        XCTAssertGreaterThan(peak,0.01)
        XCTAssertNotNil(ring.snapshot().firstRender[1])
    }
    func testMicrophoneConverterProducesFramedPCMFromActualAVAudioBuffer() throws {
        let format=AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
        let input=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:4800)!
        input.frameLength=4800
        let data=try XCTUnwrap(input.floatChannelData?[0])
        for i in 0..<4800 { data[i]=0.1 }
        let mic=try XCTUnwrap(MicCapture(input:format))
        mic.feed(input);mic.feed(input);mic.feed(input)
        let blocks=mic.drain()
        XCTAssertGreaterThanOrEqual(blocks.count,1)
        XCTAssertTrue(blocks.allSatisfy{$0.count==3200})
        XCTAssertTrue(blocks.contains{ $0.contains(where:{$0 != 0}) })
    }
    func testStreamingCaptionSegmentationAndIdleFlush() {
        var track=CaptionTrack()
        let t=Date(timeIntervalSince1970:100)
        track.append("你好，今天",now:t)
        track.append("去哪里？我想",now:t)
        track.append("买东西。",now:t)
        XCTAssertEqual(track.visibleRows.map(\.text),["你好，今天去哪里？","我想买东西。"])
        track.append("价格是3.14元",now:t)
        XCTAssertEqual(track.visibleRows.last?.text,"价格是3.14元")
        track.flushIfIdle(now:t.addingTimeInterval(2))
        XCTAssertEqual(track.rows.last?.text,"价格是3.14元")
        XCTAssertEqual(track.pending,"")
        for _ in 0..<70 { track.append("下一段。",now:t) }
        XCTAssertEqual(track.rows.count,60)
        XCTAssertEqual(Set(track.rows.map(\.id)).count,60)
    }
    func testFraming() {
        var framer = PCMFramer()
        XCTAssertTrue(framer.append(Data(repeating: 1,count: 1000)).isEmpty)
        XCTAssertEqual(framer.append(Data(repeating: 2,count: 2200)).map { $0.count }, [3200])
        XCTAssertEqual(framer.append(Data(repeating: 3,count: 3216)).map { $0.count }, [3200])
        XCTAssertEqual(framer.pending.count, 16)
    }
    func testHomeLatencyBadgeMeasuresOnlyActualRenderAndQueue() {
        let snapshot = StereoQueue.Snapshot(queued:[2400,12000],firstRender:[3_100_000_000,nil],dropped:[0,0])
        var trace = FirstAudioTiming()
        trace.noteInput(100_000_000)
        let badges = trace.badges(channels:[0,1],output:snapshot,now:4_100_000_000,measuring:true)
        XCTAssertEqual(badges[0].firstRenderMs,3000)
        XCTAssertNil(badges[0].waitingMs)
        XCTAssertEqual(badges[0].queuedMs,100)
        XCTAssertNil(badges[1].firstRenderMs)
        XCTAssertEqual(badges[1].waitingMs,4000)
        XCTAssertEqual(badges[1].queuedMs,500)
        let stopped = trace.badges(channels:[0,1],output:snapshot,now:6_100_000_000,measuring:false)
        XCTAssertEqual(stopped[0].firstRenderMs,3000)
        XCTAssertNil(stopped[0].queuedMs)
        XCTAssertNil(stopped[1].waitingMs)
        let empty = FirstAudioTiming().badges(channels:[0],output:StereoQueue.Snapshot(queued:[0,0],firstRender:[nil,nil],dropped:[0,0]),now:100,measuring:true)
        XCTAssertNil(empty[0].firstRenderMs)
        XCTAssertNil(empty[0].waitingMs)
    }
    func testFastPhraseOptInAndTiming() {
        XCTAssertNil(Wire.setup(.english)["systemInstruction"])
        let tuned = Wire.setup(.english, fastPhrases: true)
        XCTAssertEqual(tuned["model"] as? String, "models/gemini-4-live-translate")
        XCTAssertNotNil(tuned["systemInstruction"])
        var trace = FirstAudioTiming()
        trace.noteInput(100_000_000)
        trace.noteInput(200_000_000)
        trace.noteSent(0,150_000_000)
        trace.noteReceived(0,900_000_000)
        trace.noteReceived(0,2_000_000_000)
        XCTAssertEqual(FirstAudioTiming.ms(trace.input,trace.sent[0]),50)
        XCTAssertEqual(FirstAudioTiming.ms(trace.sent[0],trace.received[0]),750)
        XCTAssertNil(FirstAudioTiming.ms(trace.sent[1],trace.received[1]))
        XCTAssertNil(FirstAudioTiming.ms(100,1))
    }
    func testRenderTimingAndOverflowSnapshot() {
        let ring = StereoQueue()
        ring.enqueue(Data([232,3]),channel:1)
        XCTAssertEqual(ring.snapshot().queued,[0,1])
        XCTAssertNil(ring.snapshot().firstRender[1])
        var l=[Float](repeating:0,count:1),r=l
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            ring.render(left:lp.baseAddress!,right:rp.baseAddress!,frames:1)
        }}
        XCTAssertNotNil(ring.snapshot().firstRender[1])
        XCTAssertNil(ring.snapshot().firstRender[0])
        ring.enqueue(Data(repeating:0,count:288002),channel:0)
        XCTAssertEqual(ring.snapshot().dropped[0],1)
        ring.resetTiming()
        XCTAssertNil(ring.snapshot().firstRender[1])
        XCTAssertEqual(ring.snapshot().dropped,[0,0])
    }
    func testAllDocumentedLanguages() {
        XCTAssertEqual(Language.allCases.count,78)
        XCTAssertEqual(Set(Language.allCases.map { $0.rawValue }).count,78)
        for lang in Language.allCases {
            let gen = Wire.setup(lang)["generationConfig"] as? [String:Any]
            let target = gen?["translationConfig"] as? [String:Any]
            XCTAssertEqual(target?["targetLanguageCode"] as? String,lang.rawValue)
        }
    }
    func testSetup() {
        let setup = Wire.setup(.chinese)
        XCTAssertEqual(setup["model"] as? String, "models/gemini-4-live-translate")
        let gen = setup["generationConfig"] as? [String:Any]
        let target = gen?["translationConfig"] as? [String:Any]
        XCTAssertEqual(target?["targetLanguageCode"] as? String, "zh-Hans")
        XCTAssertEqual(target?["echoTargetLanguage"] as? Bool, false)
    }
    func testMultiplePCMParts() throws {
        let value: [String:Any] = ["serverContent":["modelTurn":["parts":[
            ["inlineData":["mimeType":"audio/pcm;rate=24000","data":"AQI="]],
            ["text":"ignored"],
            ["inlineData":["mimeType":"audio/pcm;rate=24000","data":"AwQ="]]
        ]]]]
        XCTAssertEqual(try Wire.audio(value), [Data([1,2]),Data([3,4])])
    }
    func testRejectOddPCM() {
        let value: [String:Any] = ["serverContent":["modelTurn":["parts":[
            ["inlineData":["mimeType":"audio/pcm;rate=24000","data":"AQ=="]]
        ]]]]
        XCTAssertThrowsError(try Wire.audio(value))
    }
    func testIndependentChannelsAndSwap() {
        let ring=StereoQueue()
        ring.enqueue(Data([255,127,0,128,100,0]),channel:0)
        ring.enqueue(Data([232,3,24,252]),channel:1)
        var l=[Float](repeating:0,count:3),r=l
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            ring.render(left:lp.baseAddress!,right:rp.baseAddress!,frames:3)
        } }
        XCTAssertEqual(l,[Float(32767)/32768,-1,Float(100)/32768])
        XCTAssertEqual(r,[Float(1000)/32768,Float(-1000)/32768,0])
        ring.controls(l:1,r:1,swap:true,left:true,right:true,mono:false)
        ring.enqueue(Data([1,0]),channel:0)
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            ring.render(left:lp.baseAddress!,right:rp.baseAddress!,frames:3)
        } }
        XCTAssertEqual(l,[0,0,0]); XCTAssertEqual(r,[Float(1)/32768,0,0])
    }
}

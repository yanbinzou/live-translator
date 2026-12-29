import XCTest
import AVFoundation
@testable import LiveTranslator

final class ProtocolTests: XCTestCase {
    func testDigitalSilenceAfterHealthySpeechAndGraphTransition() {
        var watch=DigitalSilenceWatchdog()
        XCTAssertFalse(watch.observe(frames:1600,hasNonzeroPCM:true,intentionallyMuted:false))
        watch.reset() // audio graph changed
        for _ in 0..<80 {
            XCTAssertFalse(watch.observe(frames:1600,hasNonzeroPCM:false,intentionallyMuted:false))
        }
        XCTAssertTrue(watch.observe(frames:1600,hasNonzeroPCM:false,intentionallyMuted:false))
        // Recovery resets the graph's health; no repeated trigger on startup.
        watch.reset()
        XCTAssertFalse(watch.observe(frames:1600,hasNonzeroPCM:false,intentionallyMuted:false))
    }
    func testDigitalSilenceWatchdogDiscardsGatedTimeAndQuietNonzeroPCM() {
        var watch=DigitalSilenceWatchdog()
        for _ in 0..<90 {
            XCTAssertFalse(watch.observe(frames:1600,hasNonzeroPCM:false,intentionallyMuted:true))
            XCTAssertFalse(watch.observe(frames:0,hasNonzeroPCM:false,intentionallyMuted:false))
        }
        for _ in 0..<90 {
            XCTAssertFalse(watch.observe(frames:1600,hasNonzeroPCM:true,intentionallyMuted:false))
        }
        for _ in 0..<80 {
            XCTAssertFalse(watch.observe(frames:1600,hasNonzeroPCM:false,intentionallyMuted:false))
        }
        XCTAssertFalse(watch.observe(frames:1600,hasNonzeroPCM:true,intentionallyMuted:false))
        XCTAssertFalse(watch.observe(frames:1600,hasNonzeroPCM:false,intentionallyMuted:false))
    }
    func testSpeakerContinuousQuietNeverBlocksOrDropsVoicedPCM() {
        let ring=StereoQueue()
        ring.controls(l:1,r:1,swap:false,left:true,right:true,mono:true)
        let quiet=Data(repeating:0,count:960)
        let voiced=Data(repeating:0x03,count:960)
        for _ in 0..<1800 { ring.enqueue(quiet,channel:0,suppressQuiet:true) }
        XCTAssertEqual(ring.snapshot().queued,[0,0])
        ring.enqueue(voiced,channel:1,suppressQuiet:true)
        for _ in 0..<1800 { ring.enqueue(quiet,channel:1,suppressQuiet:true) }
        XCTAssertEqual(ring.snapshot().queued,[0,5280])
        XCTAssertEqual(ring.snapshot().dropped,[0,0])
        XCTAssertEqual(AlternatingOutputPolicy.next(current:0,queued:ring.snapshot().queued,recentlyAudible:false,finishing:false),1)
        ring.selectPlaybackChannel(1)
        var rendered=[Float](repeating:0,count:5280)
        rendered.withUnsafeMutableBufferPointer { ring.renderMono($0.baseAddress!,frames:5280) }
        XCTAssertEqual(Array(rendered.prefix(480)),Array(repeating:Float(771)/32768,count:480))
        XCTAssertTrue(rendered.dropFirst(480).allSatisfy{$0==0})
        XCTAssertEqual(ring.snapshot().queued,[0,0])
    }
    @MainActor func testBothSpeakerRoutesStartBothDirectionsEvenWithOppositeDirectionPreference() {
        for direction in Translator.Direction.allCases {
            let targets=Translator.initialTargets(mode:.speaker,direction:direction,own:.chinese,manualPeer:.english,automatic:true,detected:nil)
            XCTAssertEqual(targets.map{$0.0},[0,1])
            XCTAssertEqual(targets.map{$0.1},[.chinese,.english])
        }
    }
    func testAlternatingOutputWaitsForActiveStreamAndTail() {
        XCTAssertEqual(AlternatingOutputPolicy.next(current:0,queued:[1,900],recentlyAudible:false,finishing:false),0)
        XCTAssertEqual(AlternatingOutputPolicy.next(current:0,queued:[0,900],recentlyAudible:true,finishing:false),0)
        XCTAssertEqual(AlternatingOutputPolicy.next(current:0,queued:[0,900],recentlyAudible:false,finishing:false),1)
        XCTAssertEqual(AlternatingOutputPolicy.next(current:1,queued:[90,0],recentlyAudible:true,finishing:false),1)
        XCTAssertEqual(AlternatingOutputPolicy.next(current:1,queued:[90,0],recentlyAudible:false,finishing:false),0)
        XCTAssertEqual(AlternatingOutputPolicy.next(current:1,queued:[0,0],recentlyAudible:false,finishing:false),0)
        XCTAssertEqual(AlternatingOutputPolicy.next(current:1,queued:[0,0],recentlyAudible:false,finishing:true),1)
    }
    func testAlternatingRendererRetainsPrivatePCMWhilePublicPlays() {
        let ring=StereoQueue()
        ring.controls(l:1,r:1,swap:false,left:true,right:true,mono:true)
        ring.enqueue(Data([0xe8,0x03]),channel:0)
        ring.enqueue(Data([0xd0,0x07]),channel:1)
        ring.selectPlaybackChannel(1)
        var sample:Float=0
        ring.renderMono(&sample,frames:1)
        XCTAssertEqual(sample,Float(2000)/32768,accuracy:0.0001)
        XCTAssertEqual(ring.snapshot().queued,[1,0])
        ring.selectPlaybackChannel(0)
        ring.renderMono(&sample,frames:1)
        XCTAssertEqual(sample,Float(1000)/32768,accuracy:0.0001)
        XCTAssertEqual(ring.snapshot().queued,[0,0])
    }
    func testChangingPeerTargetDiscardsOnlyStalePublicQueue() {
        let ring=StereoQueue()
        ring.enqueue(Data([0xe8,0x03]),channel:0)
        ring.enqueue(Data([0xd0,0x07]),channel:1)
        ring.clear(channel:1)
        XCTAssertEqual(ring.snapshot().queued,[1,0])
        ring.enqueue(Data([0xb8,0x0b]),channel:1)
        ring.selectPlaybackChannel(1)
        var sample:Float=0
        ring.renderMono(&sample,frames:1)
        XCTAssertEqual(sample,Float(3000)/32768,accuracy:0.0001)
        XCTAssertEqual(ring.snapshot().queued,[1,0])
    }
    func testSplitRouteMapNeverLeaksPrivateChannelToSpeaker() {
        XCTAssertEqual(SplitRouteMap.output([(true,false,2),(false,true,1)],total:3),[1,1,0])
        XCTAssertEqual(SplitRouteMap.output([(false,true,2),(true,false,1)],total:3),[0,0,1])
        XCTAssertNil(SplitRouteMap.output([(true,false,2)],total:2))
        XCTAssertNil(SplitRouteMap.output([(true,false,2),(false,true,2)],total:3))
        XCTAssertNil(SplitRouteMap.output([(true,false,2),(false,false,1)],total:3))
    }
    func testSplitEchoGateTracksOnlyPublicOutput() {
        let ring=StereoQueue()
        let pcm=Data([0xe8,0x03])
        ring.enqueue(pcm,channel:0)
        var a=[Float](repeating:0,count:1),b=a
        a.withUnsafeMutableBufferPointer { l in b.withUnsafeMutableBufferPointer { r in
            ring.render(left:l.baseAddress!,right:r.baseAddress!,frames:1)
        } }
        XCTAssertTrue(ring.recentlyAudible(channel:0))
        XCTAssertFalse(ring.recentlyAudible(channel:1))
        ring.enqueue(pcm,channel:1)
        ring.allowRendering(false)
        a.withUnsafeMutableBufferPointer { l in b.withUnsafeMutableBufferPointer { r in
            ring.render(left:l.baseAddress!,right:r.baseAddress!,frames:1)
        } }
        XCTAssertEqual(a,[0]);XCTAssertEqual(b,[0])
        XCTAssertFalse(ring.recentlyAudible(channel:1))
        ring.allowRendering(true)
        a.withUnsafeMutableBufferPointer { l in b.withUnsafeMutableBufferPointer { r in
            ring.render(left:l.baseAddress!,right:r.baseAddress!,frames:1)
        } }
        XCTAssertTrue(ring.recentlyAudible(channel:1))
    }
    func testLanguageCodeNormalizationForDeviceAndGemini() {
        XCTAssertEqual(Language.fromCode("zh_CN"),.chinese)
        XCTAssertEqual(Language.fromCode("zh-HK"),.traditional)
        XCTAssertEqual(Language.fromCode("ja-JP"),.japanese)
        XCTAssertEqual(Language.fromCode("pt-PT"),.portuguesePT)
        XCTAssertEqual(Language.fromCode("pt-BR"),.portugueseBR)
        XCTAssertEqual(Language.fromCode("no-NO"),.norwegian)
        XCTAssertNil(Language.fromCode("und"))
        XCTAssertNil(Language.fromCode("xx-XX"))
    }
    func testAutoPeerLocksFromProviderInputOnly() {
        var detector=PeerLanguageDetector()
        XCTAssertNil(detector.observe(code:nil,text:"こんにちは",own:.chinese))
        XCTAssertNil(detector.observe(code:"zh-Hant",text:"你好你好",own:.chinese))
        XCTAssertNil(detector.observe(code:"en",text:"OK",own:.chinese))
        XCTAssertNil(detector.observe(code:"zh-Hans",text:"好的",own:.chinese))
        XCTAssertNil(detector.observe(code:"ja-JP",text:"こ",own:.chinese))
        XCTAssertEqual(detector.observe(code:"ja",text:"んにちは",own:.chinese),.japanese)
        XCTAssertNil(detector.observe(code:"en-US",text:"Good morning",own:.chinese))
        XCTAssertEqual(detector.locked,.japanese)
    }
    @MainActor func testAutoPeerInitialRoutingSupportsUserSpeakingFirst() {
        let first=Translator.initialTargets(mode:.speaker,direction:.both,own:.chinese,manualPeer:.english,automatic:true,detected:nil)
        XCTAssertEqual(first.map{$0.0},[0,1])
        XCTAssertEqual(first.map{$0.1},[.chinese,.english])
        let detected=Translator.initialTargets(mode:.speaker,direction:.both,own:.chinese,manualPeer:.english,automatic:true,detected:.japanese)
        XCTAssertEqual(detected.map{$0.1},[.chinese,.japanese])
        let rightOnly=Translator.initialTargets(mode:.conversation,direction:.right,own:.chinese,manualPeer:.english,automatic:true,detected:nil)
        XCTAssertEqual(rightOnly.map{$0.0},[0,1])
        XCTAssertEqual(rightOnly.map{$0.1},[.chinese,.english])
        let same=Translator.initialTargets(mode:.speaker,direction:.both,own:.english,manualPeer:.english,automatic:true,detected:nil)
        XCTAssertEqual(same.map{$0.1},[.english,.chinese])
        let leftOnly=Translator.initialTargets(mode:.conversation,direction:.left,own:.chinese,manualPeer:.english,automatic:true,detected:nil)
        XCTAssertEqual(leftOnly.map{$0.0},[0])
        let manual=Translator.initialTargets(mode:.conversation,direction:.right,own:.chinese,manualPeer:.english,automatic:false,detected:nil)
        XCTAssertEqual(manual.map{$0.0},[1])
        XCTAssertEqual(manual.map{$0.1},[.english])
        let media=Translator.initialTargets(mode:.media,direction:.both,own:.chinese,manualPeer:.english,automatic:true,detected:nil)
        XCTAssertEqual(media.map{$0.0},[0])
    }
    func testGracefulDrainHonorsLateSpeechAndTurnBoundary() {
        let t=Date(timeIntervalSinceReferenceDate:100)
        var state=GracefulDrain()
        XCTAssertFalse(state.ready(now:t.addingTimeInterval(30)))
        state.lastVoiceSentAt=t
        state.endSentAt=t.addingTimeInterval(1)
        XCTAssertFalse(state.ready(now:t.addingTimeInterval(6)))
        // A late translation frame delays ending the session.
        state.lastTranslatedAt=t.addingTimeInterval(7)
        state.lastOutputAt=t.addingTimeInterval(7)
        XCTAssertFalse(state.ready(now:t.addingTimeInterval(10)))
        XCTAssertTrue(state.unresolvedOutput())
        state.lastTurnCompleteAt=t.addingTimeInterval(8)
        XCTAssertTrue(state.ready(now:t.addingTimeInterval(10)))
        XCTAssertFalse(state.unresolvedOutput())
        // Generation output after the boundary is not assumed complete.
        state.lastTranslatedAt=t.addingTimeInterval(12)
        state.lastOutputAt=t.addingTimeInterval(12)
        XCTAssertFalse(state.ready(now:t.addingTimeInterval(13)))
        XCTAssertTrue(state.unresolvedOutput())
    }
    func testGracefulDrainSilentDirectionDoesNotRequireTranslatedAudio() {
        let t=Date(timeIntervalSinceReferenceDate:100)
        var state=GracefulDrain()
        state.lastVoiceSentAt=t;state.endSentAt=t
        XCTAssertFalse(state.ready(now:t.addingTimeInterval(7)))
        XCTAssertTrue(state.ready(now:t.addingTimeInterval(8)))
        XCTAssertFalse(state.unresolvedOutput())
    }
    func testAutomaticVoiceReplicationAndSubtitleTurnCommit() {
        let plain=Wire.setup(.japanese)["generationConfig"] as? [String:Any]
        XCTAssertNil(plain?["speechConfig"])
        for language in [Language.japanese, .english] {
            let generated=Wire.setup(language,fastPhrases:true)["generationConfig"] as? [String:Any]
            XCTAssertNotNil(generated)
            XCTAssertNil(generated?["speechConfig"])
        }
        var captions=CaptionTrack()
        captions.append("末句还没标点")
        captions.flush()
        XCTAssertEqual(captions.rows.last?.text,"末句还没标点")
        XCTAssertTrue(captions.pending.isEmpty)
    }
    func testMicFormatChangeAndFinalTail() throws {
        let first=AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
        let second=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        let mic=try XCTUnwrap(MicCapture(input:first))
        for format in [first,second] {
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:4800)!
            buffer.frameLength=4800
            let ptr=try XCTUnwrap(buffer.floatChannelData?[0])
            for i in 0..<Int(buffer.frameLength) { ptr[i]=0.1 }
            mic.feed(buffer)
            mic.feed(buffer)
        }
        let blocks=mic.finishCapture()
        XCTAssertGreaterThan(blocks.count,1)
        XCTAssertTrue(blocks.allSatisfy{!$0.isEmpty && $0.count.isMultiple(of:2) && $0.count<=3200})
        XCTAssertTrue(mic.drain().isEmpty)
    }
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

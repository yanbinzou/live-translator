import XCTest
@testable import LiveTranslator

final class ProtocolTests: XCTestCase {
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
        ring.enqueue(Data([1,0]),channel:1)
        XCTAssertEqual(ring.snapshot().queued,[0,1])
        XCTAssertNil(ring.snapshot().firstRender[1])
        var l=[Float](repeating:0,count:1),r=l
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            ring.render(left:lp.baseAddress!,right:rp.baseAddress!,frames:1)
        }}
        XCTAssertNotNil(ring.snapshot().firstRender[1])
        XCTAssertNil(ring.snapshot().firstRender[0])
        ring.enqueue(Data(repeating:0,count:96002),channel:0)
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

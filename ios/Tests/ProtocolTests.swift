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

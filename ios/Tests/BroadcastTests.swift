import XCTest
import Foundation
import Network
@testable import LiveTranslator

final class BroadcastRegressionTests: XCTestCase {
    func testEmbeddedExtensionIdentityAndSignedGroupCandidates() {
        let host = "com.example.resigned"
        let good: [String:Any] = [
            "NSExtensionPointIdentifier": BroadcastConfig.extensionPoint,
            "RPBroadcastProcessMode": BroadcastConfig.sampleBufferMode,
        ]
        XCTAssertTrue(BroadcastConfig.validExtension(identifier:host+".broadcast",hostIdentifier:host,extensionInfo:good))
        XCTAssertFalse(BroadcastConfig.validExtension(identifier:"com.example.other.broadcast",hostIdentifier:host,extensionInfo:good))
        XCTAssertFalse(BroadcastConfig.validExtension(identifier:host+".broadcast",hostIdentifier:host,extensionInfo:nil))
        XCTAssertFalse(BroadcastConfig.validExtension(identifier:host+".broadcast",hostIdentifier:host,extensionInfo:["NSExtensionPointIdentifier":"other"]))
        XCTAssertEqual(BroadcastConfig.groupCandidates(identifier:host),
                       [BroadcastConfig.group,"group."+host])
        XCTAssertEqual(BroadcastConfig.groupCandidates(identifier:host+".broadcast"),
                       BroadcastConfig.groupCandidates(identifier:host))
    }

    func testBroadcastConfigurationRejectsStaleOrMalformedSessions() throws {
        let now = Date(timeIntervalSinceReferenceDate:1000)
        let valid = BroadcastConfig(token:UUID().uuidString,port:12345,createdAt:now)
        XCTAssertTrue(valid.fresh(now:now))
        XCTAssertTrue(valid.fresh(now:now.addingTimeInterval(120)))
        XCTAssertFalse(valid.fresh(now:now.addingTimeInterval(121)))
        XCTAssertFalse(valid.fresh(now:now.addingTimeInterval(-6)))
        XCTAssertFalse(BroadcastConfig(token:"not a uuid",port:12345,createdAt:now).valid)
        XCTAssertFalse(BroadcastConfig(token:UUID().uuidString,port:0,createdAt:now).valid)
        let encoded = try JSONEncoder().encode(valid)
        XCTAssertEqual(try JSONDecoder().decode(BroadcastConfig.self,from:encoded),valid)
        let terminal = BroadcastPeerStatus(token:valid.token,failure:.peerTimeout)
        let status = try JSONDecoder().decode(BroadcastPeerStatus.self,from:JSONEncoder().encode(terminal))
        XCTAssertEqual(status.token, valid.token)
        XCTAssertEqual(status.failure,.peerTimeout)
    }

    // Exercises the actual Network.framework factories shared by app and extension,
    // not a fake ReplayKit broadcast; an unsigned simulator cannot validate signing.
    func testLoopbackTransportTransfersAuthenticatedPCM() throws {
        let queue = DispatchQueue(label:"test.broadcast.loopback")
        let received = expectation(description:"receive authenticated loopback PCM")
        let listener = try BroadcastTransport.makeListener()
        let token = UUID().uuidString
        let pcm = Data(repeating:0x12,count:3200)
        let packet = CapturePacket.encode(token:token,kind:CapturePacket.pcm,sequence:71,data:pcm)
        var outbound: NWConnection?
        var inbound: NWConnection?
        listener.newConnectionHandler = { connection in
            guard inbound == nil else { connection.cancel(); return }
            inbound = connection
            connection.start(queue:queue)
            connection.receiveMessage { data,_,_,error in
                XCTAssertNil(error)
                let frame = data.flatMap { CapturePacket.decode($0,token:token) }
                XCTAssertEqual(frame?.kind,CapturePacket.pcm)
                XCTAssertEqual(frame?.sequence,71)
                XCTAssertEqual(frame?.data,pcm)
                received.fulfill()
            }
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                guard outbound == nil else { return }
                guard let port = listener.port, port.rawValue != 0 else { XCTFail("listener has no bound port"); return }
                let peer = BroadcastTransport.makePeer(port:port)
                outbound = peer
                peer.stateUpdateHandler = { state in
                    if case .ready = state {
                        peer.send(content:packet,completion:.contentProcessed { XCTAssertNil($0) })
                    } else if case .failed(let error) = state { XCTFail("peer failed: \(error)") }
                }
                peer.start(queue:queue)
            } else if case .failed(let error) = state { XCTFail("listener failed: \(error)") }
        }
        listener.start(queue:queue)
        wait(for:[received],timeout:10)
        queue.sync {
            outbound?.stateUpdateHandler=nil
            outbound?.cancel(); inbound?.cancel()
            listener.stateUpdateHandler=nil; listener.newConnectionHandler=nil; listener.cancel()
        }
    }
}

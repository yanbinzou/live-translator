import ReplayKit
import AVFoundation
import CoreMedia
import Network

// ReplayKit runs this system-managed extension while another app is foreground.
// The extension ignores microphone and video buffers, never accesses the API key,
// and transmits only 16 kHz PCM locally to the authenticated containing app.
final class SampleHandler: RPBroadcastSampleHandler {
    private let processing = DispatchQueue(label:"live-translator.broadcast.samples")
    private var config: BroadcastConfig?
    private var pipe: NWConnection?
    private var timer: DispatchSourceTimer?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private let target = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:true)!
    private var framer = PCMFramer()
    private var sequence: UInt32 = 0
    private var inFlight = 0
    private var ready = false, finished = false
    override func broadcastStarted(withSetupInfo setupInfo: [String : NSObject]?) {
        processing.sync {
            guard let c = BroadcastConfig.read(), let port = NWEndpoint.Port(rawValue:c.port) else {
                self.finished = true; self.finishBroadcastWithError(BroadcastError.inactive); return
            }
            self.config = c
            let pipe = NWConnection(host:"127.0.0.1",port:port,using:.udp)
            self.pipe = pipe
            pipe.stateUpdateHandler = { [weak self] state in
                guard let self = self, !self.finished else { return }
                switch state {
                case .ready: self.ready = true; self.send(CapturePacket.start)
                case .failed: self.fail(BroadcastError.listener)
                default: break
                }
            }
            pipe.start(queue:processing)
            let timer = DispatchSource.makeTimerSource(queue:processing)
            self.timer = timer
            timer.schedule(deadline:.now()+1,repeating:1)
            timer.setEventHandler { [weak self] in
                guard let self = self, !self.finished else { return }
                guard BroadcastConfig.read() == self.config else { self.fail(BroadcastError.inactive); return }
                self.send(CapturePacket.heartbeat)
            }
            timer.resume()
        }
    }
    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .audioApp else { return }
        processing.sync {
            guard self.ready,!self.finished else { return }
            self.processAudio(sampleBuffer)
        }
    }
    private func processAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              let format = AVAudioFormat(streamDescription:asbd) else { return }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0,frames <= 48000,format.sampleRate > 0,
              let input = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(frames)) else { return }
        input.frameLength = AVAudioFrameCount(frames)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer,at:0,frameCount:Int32(frames),into:input.mutableAudioBufferList) == noErr else { return }
        if sourceFormat != format {
            sourceFormat = format; converter = AVAudioConverter(from:format,to:target); framer = PCMFramer()
        }
        guard let converter = converter,
              let output = AVAudioPCMBuffer(pcmFormat:target,frameCapacity:AVAudioFrameCount(ceil(Double(frames)*16000/format.sampleRate)+64)) else { return }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to:output,error:&error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return input
        }
        guard error == nil,status != .error,let pcm = output.int16ChannelData?[0],output.frameLength > 0 else { return }
        for block in framer.append(Data(bytes:pcm,count:Int(output.frameLength)*2)) {
            sequence &+= 1
            if inFlight < 10 { send(CapturePacket.pcm,block) }
        }
    }
    private func send(_ kind: UInt8, _ payload: Data = Data()) {
        guard let c = config, let pipe = pipe,ready,!finished else { return }
        inFlight += 1
        pipe.send(content:CapturePacket.encode(token:c.token,kind:kind,sequence:sequence,data:payload),completion:.contentProcessed { [weak self] error in
            guard let self = self else { return }
            self.inFlight = max(0,self.inFlight-1)
            if error != nil && !self.finished { self.fail(BroadcastError.listener) }
        })
    }
    override func broadcastPaused() { processing.sync { framer = PCMFramer() } }
    override func broadcastResumed() { processing.sync { framer = PCMFramer() } }
    override func broadcastFinished() {
        processing.sync {
            if !finished { send(CapturePacket.finish) }
            finishLocal()
        }
    }
    private func finishLocal() {
        finished = true;ready = false;timer?.cancel();timer = nil
        pipe?.cancel();pipe = nil;converter = nil;framer = PCMFramer()
    }
    private func fail(_ error: Error) {
        guard !finished else { return }
        finishLocal();finishBroadcastWithError(error)
    }
}

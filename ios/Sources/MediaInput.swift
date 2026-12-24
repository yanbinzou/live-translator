import Foundation
import AVFoundation
import CoreMedia
import AudioToolbox

// Read own non-DRM file at its AVPlayer clock, before original playback volume.
@MainActor final class MediaInput {
    let player = AVPlayer()
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var next: CMSampleBuffer?
    private var framer = PCMFramer()
    private var frames: [Data] = []
    private var nextSend: TimeInterval = 0
    private var converter: AVAudioConverter?
    private var converterFormat: AVAudioFormat?
    private var firstSample = true
    private var position: TimeInterval = 0
    private var scopedURL: URL?
    private(set) var fileName = ""
    private(set) var duration: Double = 0
    var loaded: Bool { player.currentItem != nil }
    var ended: Bool { reader?.status == .completed && next == nil && framer.pending.isEmpty && frames.isEmpty }
    var playing: Bool { player.rate > 0 }

    func open(_ url: URL) throws {
        close()
        let scope = url.startAccessingSecurityScopedResource()
        if scope { scopedURL = url }
        let asset = AVURLAsset(url: url)
        guard !asset.hasProtectedContent, asset.isPlayable,
              !asset.tracks(withMediaType: .audio).isEmpty else {
            close(); throw LiveIssue.message("无可用音轨、DRM 或媒体不受支持")
        }
        let seconds = CMTimeGetSeconds(asset.duration)
        guard seconds.isFinite, seconds > 0 else { close(); throw LiveIssue.message("只支持本地有限时长非 DRM 文件") }
        duration = seconds; fileName = url.lastPathComponent
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        player.volume = 0.1
    }
    func begin() throws {
        guard let asset = player.currentItem?.asset, let track = asset.tracks(withMediaType: .audio).first else { throw LiveIssue.message("请选择本地音视频") }
        pause()
        let r = try AVAssetReader(asset: asset)
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false])
        guard r.canAdd(o) else { throw LiveIssue.message("无法解码本地音轨") }
        r.add(o)
        position = max(0,player.currentTime().seconds)
        guard position < duration else { throw LiveIssue.message("请先跳转到媒体开始位置") }
        nextSend = position; firstSample = true
        r.timeRange = CMTimeRange(start: CMTime(seconds: position, preferredTimescale: 600), end: asset.duration)
        guard r.startReading() else { throw LiveIssue.message("读取媒体音轨失败") }
        reader = r; output = o
        next = o.copyNextSampleBuffer()
        player.play()
    }
    // poll drives reading only as media time advances. Process max 2s worth per tick.
    func drain() throws -> [Data] {
        guard let reader = reader, let output = output else { return [] }
        let now = player.currentTime().seconds
        guard now.isFinite else { return [] }
        var chunks: [Data] = []
        while let sample = next, sample.presentationTimeStamp.seconds <= now + 0.05, frames.count < 10 {
            if firstSample {
                nextSend = max(position,sample.presentationTimeStamp.seconds)
                firstSample = false
            }
            let data = try decode(sample)
            frames.append(contentsOf: framer.append(data))
            next = output.copyNextSampleBuffer()
        }
        if reader.status == .failed { throw LiveIssue.message("本地音轨解码中断") }
        if reader.status == .completed && next == nil && !framer.pending.isEmpty { frames.append(framer.finish()) }
        // Each chunk is released against the AVPlayer clock; the final partial chunk is allowed at EOF.
        while !frames.isEmpty, chunks.count < 3, now + 0.01 >= nextSend + Double(frames[0].count)/32000 {
            let block = frames.removeFirst()
            chunks.append(block); nextSend += Double(block.count)/32000
        }
        if reader.status == .completed && next == nil && now >= duration-0.05 && !frames.isEmpty {
            chunks.append(contentsOf: frames); frames.removeAll()
        }
        return chunks
    }
    // Decode reader's native sample rate/channel count; explicit PCM16 packing, then resample with AVAudioConverter.
    private func decode(_ sample: CMSampleBuffer) throws -> Data {
        guard let desc = sample.formatDescription,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              let block = sample.dataBuffer else {
            throw LiveIssue.message("媒体 PCM 格式或缓冲不可用")
        }
        let a = stream.pointee
        guard a.mFormatID == kAudioFormatLinearPCM, a.mSampleRate.isFinite,
              a.mSampleRate >= 8000, a.mSampleRate <= 192000,
              a.mChannelsPerFrame > 0, a.mChannelsPerFrame <= 8,
              a.mBitsPerChannel == 16, a.mBytesPerFrame == 2*a.mChannelsPerFrame,
              a.mFormatFlags & kAudioFormatFlagIsFloat == 0,
              a.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              a.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              a.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 else {
            throw LiveIssue.message("媒体解码 PCM 布局不受支持")
        }
        let bytes = CMBlockBufferGetDataLength(block)
        let nframes = sample.numSamples
        guard nframes > 0, bytes == nframes*Int(a.mBytesPerFrame), bytes <= 1_048_576,
              Double(nframes)/a.mSampleRate <= 2 else {
            throw LiveIssue.message("媒体 PCM 帧长度异常")
        }
        guard let native = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: a.mSampleRate,
                                        channels: a.mChannelsPerFrame, interleaved: true),
              let input = AVAudioPCMBuffer(pcmFormat: native, frameCapacity: AVAudioFrameCount(nframes)),
              let source = input.int16ChannelData?[0] else {
            throw LiveIssue.message("媒体 PCM 缓冲初始化失败")
        }
        input.frameLength = AVAudioFrameCount(nframes)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes,
                                       destination: UnsafeMutableRawPointer(source)) == kCMBlockBufferNoErr else {
            throw LiveIssue.message("媒体 PCM 读取失败")
        }
        if a.mSampleRate == 16000 && a.mChannelsPerFrame == 1 { return Data(bytes: source,count:bytes) }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true) else {
            throw LiveIssue.message("目标 PCM 格式不可用")
        }
        if converterFormat != native {
            converter = AVAudioConverter(from:native,to:target); converterFormat = native
        }
        guard let c = converter,
              let out = AVAudioPCMBuffer(pcmFormat:target,
                       frameCapacity:AVAudioFrameCount(ceil(Double(nframes)*16000/a.mSampleRate)+64)) else {
            throw LiveIssue.message("媒体重采样器初始化失败")
        }
        var error: NSError?
        var supplied = false
        let status = c.convert(to:out,error:&error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return input
        }
        guard status != .error, error == nil, let dest = out.int16ChannelData?[0] else {
            throw LiveIssue.message("媒体 PCM 重采样失败")
        }
        return Data(bytes: dest, count: Int(out.frameLength)*2)
    }
    func seek(_ seconds: Double, finished: @escaping () -> Void) {
        pause()
        player.seek(to: CMTime(seconds: min(duration,max(0,seconds)),preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { _ in DispatchQueue.main.async { finished() } }
    }
    func pause() {
        player.pause()
        reader?.cancelReading(); reader = nil; output = nil; next = nil; framer = PCMFramer(); frames.removeAll(); converter=nil; converterFormat=nil; firstSample=true
    }
    func close() {
        pause(); player.replaceCurrentItem(with: nil)
        scopedURL?.stopAccessingSecurityScopedResource(); scopedURL=nil; fileName=""; duration=0
    }
}

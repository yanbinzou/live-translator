import Foundation

// Fixed-size per-channel ring. Callback uses try-lock to avoid blocking realtime rendering.
final class StereoQueue {
    private let lock = NSLock()
    private var samples = [Array(repeating: Float(0), count: 144000), Array(repeating: Float(0), count: 144000)]
    private var head = [0,0], count = [0,0]
    private var gains: [Float] = [1,1]
    private var swapped = false
    private var enabled = [true,true]
    private var mono = false
    private var renderingEnabled=true
    // Alternate output must preserve the other channel instead of consuming it.
    private var selectedPlaybackChannel:Int?
    func selectPlaybackChannel(_ channel:Int?) {
        lock.lock();defer { lock.unlock() }
        selectedPlaybackChannel=channel
    }
    func allowRendering(_ enabled:Bool) { lock.lock();renderingEnabled=enabled;lock.unlock() }
    private var firstRender: [UInt64?] = [nil, nil]
    private var dropped = [0,0]
    private var received = [0,0], audible = [0,0], interruptions = [0,0]
    private var quietRun = [0,0], suppressedQuiet = [0,0]
    private var lastAudible: UInt64?
    private var lastAudibleByChannel: [UInt64?] = [nil,nil]
    struct Snapshot {
        let queued: [Int]
        let firstRender: [UInt64?]
        let dropped: [Int]
    }
    func resetTiming() {
        lock.lock(); defer { lock.unlock() }
        firstRender = [nil,nil]; dropped = [0,0]; quietRun=[0,0]; suppressedQuiet=[0,0]; received = [0,0]; audible = [0,0]; interruptions = [0,0]; lastAudible=nil; lastAudibleByChannel=[nil,nil]
    }
    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(queued: count, firstRender: firstRender, dropped: dropped)
    }
    func metrics() -> String {
        lock.lock(); defer { lock.unlock() }
        return (0..<2).map { i in
            "\(i == 0 ? "我的译文" : "对方译文")：返回 PCM \(received[i]*1000/24000) ms · 非静音渲染 \(audible[i]*1000/24000) ms · 抑制空白 \(suppressedQuiet[i]*1000/24000) ms · 服务端中断 \(interruptions[i]) 次"
        }.joined(separator:"\n")
    }
    func recentlyAudible(now:UInt64=DispatchTime.now().uptimeNanoseconds, tailMs:UInt64=450,channel:Int?=nil) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let selected=channel.flatMap { (0..<2).contains($0) ? lastAudibleByChannel[$0] : nil }
        guard let last=(channel == nil ? lastAudible : selected),now>=last else { return false }
        return now-last <= tailMs*1_000_000
    }
    func noteInterruption(_ channel: Int) {
        guard (0..<2).contains(channel) else { return }
        lock.lock(); defer { lock.unlock() }
        interruptions[channel] += 1
    }
    func controls(l: Float, r: Float, swap: Bool, left: Bool, right: Bool, mono: Bool) {
        lock.lock(); defer { lock.unlock() }
        gains = [l,r]; swapped = swap; enabled = [left,right]; self.mono = mono
    }
    func enqueue(_ data: Data, channel: Int, suppressQuiet:Bool=false) {
        guard channel == 0 || channel == 1 else { return }
        lock.lock(); defer { lock.unlock() }
        received[channel] += data.count / 2
        guard enabled[channel] else { return }
        let n = samples[channel].count
        data.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
            let end=bytes.count-bytes.count%2
            func sample(_ i:Int) -> Int16 {
                Int16(bitPattern:UInt16(bytes[i]) | (UInt16(bytes[i+1])<<8))
            }
            for start in stride(from:0,to:end,by:960) {
                let stop=min(end,start+960)
                let frames=(stop-start)/2
                if suppressQuiet {
                    let voiced=stride(from:start,to:stop,by:2).contains { abs(Int(sample($0)))>32 }
                    if voiced { quietRun[channel]=0 }
                    else {
                        let keep=count[channel]>0 && quietRun[channel]+frames<=4800
                        quietRun[channel]=min(4800,quietRun[channel]+frames)
                        if !keep { suppressedQuiet[channel]+=frames;continue }
                    }
                }
                for i in stride(from:start,to:stop,by:2) {
                    if count[channel] == n { head[channel] = (head[channel]+1)%n; count[channel]-=1; dropped[channel]+=1 }
                    samples[channel][(head[channel]+count[channel])%n] = Float(sample(i))/32768
                    count[channel]+=1
                }
            }
        }
    }
    func clear(channel: Int? = nil) {
        lock.lock(); defer { lock.unlock() }
        for i in 0..<2 where channel == nil || channel == i { head[i]=0; count[i]=0; quietRun[i]=0 }; if channel == nil { lastAudible=nil;lastAudibleByChannel=[nil,nil] }
    }
    // Consume each channel once, with either a stereo or a true mono output.
    // A mono hardware route must never fall through to a silenced stereo callback.
    private func pull(_ channel:Int, now:UInt64) -> Float {
        guard selectedPlaybackChannel == nil || selectedPlaybackChannel == channel, count[channel] > 0 else { return 0 }
        let v = enabled[channel] ? samples[channel][head[channel]] * gains[channel] : 0
        head[channel]=(head[channel]+1)%samples[channel].count; count[channel]-=1
        if abs(v) >= 0.002 {
            audible[channel] += 1
            lastAudible = now
            lastAudibleByChannel[channel]=now
            if firstRender[channel] == nil { firstRender[channel] = now }
        }
        return v
    }
    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard lock.try() else {
            for i in 0..<frames { left[i]=0; right[i]=0 }; return
        }
        defer { lock.unlock() }
        guard renderingEnabled else { for i in 0..<frames { left[i]=0;right[i]=0 };return }
        let now=DispatchTime.now().uptimeNanoseconds
        for i in 0..<frames {
            let a=pull(0,now:now), b=pull(1,now:now)
            if mono { let mixed = max(-1,min(1,a+b)); left[i]=mixed; right[i]=mixed }
            else if swapped { left[i]=b; right[i]=a }
            else { left[i]=a; right[i]=b }
        }
    }
    func renderMono(_ dest: UnsafeMutablePointer<Float>, frames:Int) {
        guard lock.try() else { for i in 0..<frames { dest[i]=0 }; return }
        defer { lock.unlock() }
        guard renderingEnabled else { for i in 0..<frames { dest[i]=0 };return }
        let now=DispatchTime.now().uptimeNanoseconds
        for i in 0..<frames { dest[i] = max(-1,min(1,pull(0,now:now)+pull(1,now:now))) }
    }

}

// Gradual, bounded, pitch-preserving playback rate controller. The actual time
// stretch is performed by AVAudioUnitTimePitch; neither samples nor phrases
// are deleted by this controller. The existing bounded ring protects overload.
enum CatchUpRate {
    static func target(queuedSamples: [Int], enabled: Bool) -> Float {
        guard enabled else { return 1 }
        let ms = Double(queuedSamples.max() ?? 0) / 24
        if ms < 450 { return 1 }
        return Float(min(1.20,1 + (ms-450)/6500))
    }
    static func next(current: Float, queuedSamples: [Int], enabled: Bool) -> Float {
        let desired = target(queuedSamples:queuedSamples,enabled:enabled)
        if !enabled || desired == 1 { return max(1,current-0.045) }
        return min(1.20,max(1,current + min(0.025,max(-0.045,desired-current))))
    }
}

// Do not change a route before the active stream and its audible tail are done.
enum AlternatingOutputPolicy {
    static func next(current:Int,queued:[Int],recentlyAudible:Bool,finishing:Bool) -> Int {
        guard queued.count==2,(0..<2).contains(current),queued[current]==0,!recentlyAudible else { return current }
        if current==0 { return queued[1]>0 ? 1 : 0 }
        return !finishing || queued[0]>0 ? 0 : 1
    }
}

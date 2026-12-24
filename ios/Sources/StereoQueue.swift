import Foundation

// Fixed-size per-channel ring. Callback uses try-lock to avoid blocking realtime rendering.
final class StereoQueue {
    private let lock = NSLock()
    private var samples = [Array(repeating: Float(0), count: 48000), Array(repeating: Float(0), count: 48000)]
    private var head = [0,0], count = [0,0]
    private var gains: [Float] = [1,1]
    private var swapped = false
    private var enabled = [true,true]
    private var mono = false
    private var firstRender: [UInt64?] = [nil, nil]
    private var dropped = [0,0]
    struct Snapshot {
        let queued: [Int]
        let firstRender: [UInt64?]
        let dropped: [Int]
    }
    func resetTiming() {
        lock.lock(); defer { lock.unlock() }
        firstRender = [nil,nil]; dropped = [0,0]
    }
    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(queued: count, firstRender: firstRender, dropped: dropped)
    }
    func controls(l: Float, r: Float, swap: Bool, left: Bool, right: Bool, mono: Bool) {
        lock.lock(); defer { lock.unlock() }
        gains = [l,r]; swapped = swap; enabled = [left,right]; self.mono = mono
    }
    func enqueue(_ data: Data, channel: Int) {
        guard channel == 0 || channel == 1 else { return }
        lock.lock(); defer { lock.unlock() }
        guard enabled[channel] else { return }
        let n = samples[channel].count
        data.withUnsafeBytes { bytes in
            for i in stride(from: 0, to: bytes.count - bytes.count % 2, by: 2) {
                let s = Int16(bitPattern: UInt16(bytes[i]) | (UInt16(bytes[i+1]) << 8))
                if count[channel] == n { head[channel] = (head[channel]+1)%n; count[channel]-=1; dropped[channel]+=1 }
                samples[channel][(head[channel]+count[channel])%n] = Float(s)/32768
                count[channel]+=1
            }
        }
    }
    func clear(channel: Int? = nil) {
        lock.lock(); defer { lock.unlock() }
        for i in 0..<2 where channel == nil || channel == i { head[i]=0; count[i]=0 }
    }
    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard lock.try() else {
            for i in 0..<frames { left[i]=0; right[i]=0 }; return
        }
        defer { lock.unlock() }
        for i in 0..<frames {
            var a: Float = 0, b: Float = 0
            if count[0] > 0 {
                if enabled[0] { a = samples[0][head[0]] * gains[0]; if firstRender[0] == nil { firstRender[0] = DispatchTime.now().uptimeNanoseconds } }
                head[0]=(head[0]+1)%samples[0].count; count[0]-=1
            }
            if count[1] > 0 {
                if enabled[1] { b = samples[1][head[1]] * gains[1]; if firstRender[1] == nil { firstRender[1] = DispatchTime.now().uptimeNanoseconds } }
                head[1]=(head[1]+1)%samples[1].count; count[1]-=1
            }
            if mono { let mixed = max(-1,min(1,a+b)); left[i]=mixed; right[i]=mixed }
            else if swapped { left[i]=b; right[i]=a }
            else { left[i]=a; right[i]=b }
        }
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

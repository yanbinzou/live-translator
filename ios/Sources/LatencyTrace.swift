import Foundation

// Diagnostic timestamps only; no audio, transcript, network address or key is persisted.
// The initial voiced PCM threshold is not a linguistic turn boundary.
struct AudioLatencyBadge: Identifiable, Equatable {
    let channel: Int
    let firstRenderMs: Int?
    let waitingMs: Int?
    let queuedMs: Int?
    var id: Int { channel }
}

struct FirstAudioTiming {
    var input: UInt64?
    var sent: [UInt64?] = [nil,nil]
    var received: [UInt64?] = [nil,nil]
    mutating func noteInput(_ now: UInt64) { if input == nil { input = now } }
    mutating func noteSent(_ channel: Int, _ now: UInt64) {
        guard sent.indices.contains(channel), sent[channel] == nil else { return }
        sent[channel] = now
    }
    mutating func noteReceived(_ channel: Int, _ now: UInt64) {
        guard received.indices.contains(channel), received[channel] == nil else { return }
        received[channel] = now
    }
    static func ms(_ start: UInt64?, _ end: UInt64?) -> Int? {
        guard let start = start, let end = end, end >= start else { return nil }
        return Int((end - start) / 1_000_000)
    }
    // A monotonic measured first-input-to-render time, then instantaneous local queue length.
    // There is no guaranteed per-phrase source/output alignment during continuous speech.
    func badges(channels: [Int], output: StereoQueue.Snapshot, now: UInt64, measuring: Bool) -> [AudioLatencyBadge] {
        channels.compactMap { channel in
            guard sent.indices.contains(channel), output.firstRender.indices.contains(channel),
                  output.queued.indices.contains(channel) else { return nil }
            let first = Self.ms(input, output.firstRender[channel])
            return AudioLatencyBadge(channel: channel,
                firstRenderMs: first,
                waitingMs: measuring && first == nil ? Self.ms(input, now) : nil,
                queuedMs: measuring ? output.queued[channel]*1000/24000 : nil)
        }
    }
    func report(channels: [Int], output: StereoQueue.Snapshot, ioMs: Int, routeMs: Int) -> String {
        func label(_ value: Int?) -> String { value.map { "\($0) ms" } ?? "等待" }
        var rows = ["首次有效输入 → 首个译音（仅本次会话）"]
        for channel in channels where sent.indices.contains(channel) {
            rows.append("\(channel == 0 ? "我的译文" : "对方译文")：\n上行提交 \(label(Self.ms(input,sent[channel]))) · 首包返回 \(label(Self.ms(sent[channel],received[channel])))\n首包到本机渲染 \(label(Self.ms(received[channel],output.firstRender[channel]))) · 当前队列 \(output.queued[channel]*1000/24000) ms · 溢出丢弃 \(output.dropped[channel]) 样本")
        }
        rows.append("系统 I/O 缓冲 \(ioMs) ms · 系统报告输出延迟 \(routeMs) ms（不等于实测耳机声学延迟）")
        return rows.joined(separator: "\n")
    }
}

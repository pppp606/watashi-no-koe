import AVFAudio
import Foundation

struct PlaybackStalled: LocalizedError { var errorDescription: String? { "音声の出力が止まりました" } }

/// 両モデルで同じ再生経路。最初の出力バッファが要求された時刻を観測点にする
@MainActor
final class Player {
    private final class Feed: @unchecked Sendable {
        let samples: UnsafeMutableBufferPointer<Float>
        let gain: Float
        // レンダースレッドだけが書く。読むのは値が 0 から変わった後
        nonisolated(unsafe) var position = 0
        nonisolated(unsafe) var firstHostTime: UInt64 = 0
        init(_ s: [Float], gain: Float) {
            samples = .allocate(capacity: s.count)
            _ = samples.initialize(from: s)
            self.gain = gain
        }
        deinit { samples.deallocate() }
    }

    private var engine: AVAudioEngine?
    private var generation = 0

    static func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
    }

    struct Timing { let requested: Double, firstBuffer: Double?, finished: Bool }

    /// 最後まで鳴るか、止められるまで待つ
    func play(_ samples: [Float], sampleRate: Int, gain: Float) async throws -> Timing {
        stop()
        generation += 1
        let mine = generation
        let requested = nowMS()
        try Self.activate()
        let feed = Feed(samples, gain: gain)
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!
        let node = AVAudioSourceNode(format: format) { _, time, frames, list in
            if feed.firstHostTime == 0 { feed.firstHostTime = max(1, time.pointee.mHostTime) }
            let out = UnsafeMutableAudioBufferListPointer(list)[0].mData!.assumingMemoryBound(to: Float.self)
            let count = min(Int(frames), feed.samples.count - feed.position)
            for i in 0..<Int(frames) { out[i] = i < count ? feed.samples[feed.position + i] * feed.gain : 0 }
            feed.position += max(0, count)
            return noErr
        }
        let engine = AVAudioEngine()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        self.engine = engine
        // 出力先の切り替えや割り込みで出力が止まると position が進まない。続きから鳴らし直し、だめなら失敗にする
        var seen = -1, movedAt = nowMS(), restarts = 0
        while mine == generation, feed.position < feed.samples.count {
            try? await Task.sleep(for: .milliseconds(20))
            guard mine == generation else { break }
            if feed.position != seen { seen = feed.position; movedAt = nowMS(); continue }
            guard nowMS() - movedAt > 700 else { continue }
            restarts += 1
            guard restarts <= 3 else { stop(); throw PlaybackStalled() }
            engine.stop()
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            try? Self.activate()
            try? engine.start()
            movedAt = nowMS()
        }
        let finished = mine == generation
        if finished { try? await Task.sleep(for: .milliseconds(150)); if mine == generation { stop() } }
        let first = feed.firstHostTime > 0 ? AVAudioTime.seconds(forHostTime: feed.firstHostTime) * 1000 : nil
        return Timing(requested: requested, firstBuffer: first, finished: finished)
    }

    func stop() {
        generation += 1
        engine?.stop()
        engine = nil
    }
}

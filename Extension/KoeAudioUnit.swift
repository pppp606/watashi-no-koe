import AVFAudio
import AudioToolbox
import Foundation
import KoeCore
import os

public final class KoeAudioUnitFactory: NSObject, AUAudioUnitFactory {
    public func beginRequest(with context: NSExtensionContext) {}
    @objc public func createAudioUnit(with description: AudioComponentDescription) throws -> AUAudioUnit {
        try KoeAudioUnit(componentDescription: description, options: [])
    }
}

/// 1回の要求の PCM。生成側が追記し、レンダー側が読む。レンダー側はロックを試すだけで待たない
private final class Feed: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var samples: [Float] = []
    private var position = 0
    private var ended = false
    // 観測用。レンダー側だけが書く
    private(set) var firstRenderMS: Double?
    private(set) var firstOutputMS: Double?
    private(set) var waitedFrames = 0
    private(set) var renderedFrames = 0

    func append(_ s: [Float]) { os_unfair_lock_lock(&lock); samples = s; os_unfair_lock_unlock(&lock) }
    func end() { os_unfair_lock_lock(&lock); ended = true; os_unfair_lock_unlock(&lock) }

    /// 戻り値は、すべて出し終えたか
    func render(_ out: UnsafeMutablePointer<Float>, _ frames: Int) -> Bool {
        if firstRenderMS == nil { firstRenderMS = nowMS() }
        guard os_unfair_lock_trylock(&lock) else {
            out.update(repeating: 0, count: frames); waitedFrames += frames
            return false
        }
        defer { os_unfair_lock_unlock(&lock) }
        let count = min(frames, samples.count - position)
        if count > 0 {
            if firstOutputMS == nil { firstOutputMS = nowMS() }
            samples.withUnsafeBufferPointer { out.update(from: $0.baseAddress! + position, count: count) }
            position += count; renderedFrames += count
        }
        if count < frames { (out + count).update(repeating: 0, count: frames - count) }
        if count == 0 && !ended { waitedFrames += frames }
        return ended && position >= samples.count
    }
}

/// レンダーブロックに渡す現在の要求
private final class Current: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var feed: Feed?
    func set(_ f: Feed?) { os_unfair_lock_lock(&lock); let old = feed; feed = f; os_unfair_lock_unlock(&lock); _ = old }
    func tryGet() -> Feed? { guard os_unfair_lock_trylock(&lock) else { return nil }; defer { os_unfair_lock_unlock(&lock) }; return feed }
}

/// 1つの拡張プロセスは1つのモデルだけを扱う。モデルは最初の要求でロードし、以後は保持する
public final class KoeAudioUnit: AVSpeechSynthesisProviderAudioUnit, @unchecked Sendable {
    static let model = ModelID(rawValue: Bundle.main.object(forInfoDictionaryKey: "KoeModel") as? String ?? "") ?? .irodori
    static let sampleRate = 48_000
    static let modelVoice = "local.watashi.koe.\(model.rawValue).voice"
    /// 経路の確認用。合成せず短い音を返す。モデルの結果には入れない
    static let toneVoice = "local.watashi.koe.\(model.rawValue).tone"
    private static let showsTestVoices = Bundle.main.object(forInfoDictionaryKey: "KoeTestVoices") as? String == "YES"
    private static let log = Logger(subsystem: "local.watashi.koe", category: "extension")

    private let bus: AUAudioUnitBus
    private var busses: AUAudioUnitBusArray!
    private let current = Current()
    /// 実機の拡張は App Group を読めても書けないので、記録は拡張自身の領域に置く
    private let store = ResultStore(url: KoePaths.support.appendingPathComponent("results/ext-\(model.rawValue).jsonl"))
    private let session = ISO8601DateFormatter().string(from: Date())
    private let state = NSLock()
    private var task: Task<Void, Never>?
    private var feed: Feed?
    /// OS は1つのプロセスに複数の Audio Unit を作る。実行中の要求を異常終了と誤らないよう、確認はプロセスごとに1回だけ
    private static let recovered: Trial? = ResultStore(url: KoePaths.support.appendingPathComponent("results/ext-\(model.rawValue).jsonl")).recover()
    private static let engine = OSAllocatedUnfairLock<(any SpeechEngine)?>(initialState: nil)

    @objc override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions) throws {
        bus = try AUAudioUnitBus(format: AVAudioFormat(standardFormatWithSampleRate: Double(Self.sampleRate), channels: 1)!)
        try super.init(componentDescription: componentDescription, options: options)
        busses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [bus])
        _ = Self.recovered
        let root = KoePaths.root.path
        event("init groupRead=\((try? FileManager.default.contentsOfDirectory(atPath: root).count) ?? -1) groupWrite=\(access(root, W_OK) == 0)")
    }

    public override var outputBusses: AUAudioUnitBusArray { busses }
    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            let saved = VoiceLibrary().voices.map { ("私の声 \($0.name)", $0.voiceID) }
            return saved.map {
                AVSpeechSynthesisProviderVoice(name: $0.0, identifier: $0.1, primaryLanguages: ["ja-JP"], supportedLanguages: ["ja-JP"])
            } + (Self.showsTestVoices ? [("私の声 \(Self.model.label)", Self.modelVoice), ("私の声 経路確認 \(Self.model.label)", Self.toneVoice)] : []).map {
                AVSpeechSynthesisProviderVoice(name: $0.0, identifier: $0.1, primaryLanguages: ["ja-JP"], supportedLanguages: ["ja-JP"])
            }
        }
        set {}
    }

    public override func allocateRenderResources() throws { try super.allocateRenderResources(); event("allocate") }

    private func trial(_ kind: TrialKind) -> Trial {
        var t = Trial(session: session, route: .extension, model: Self.model.rawValue, kind: kind)
        t.pid = getpid()
        t.processAgeMS = DeviceInfo.processAgeMS
        t.memStart = Footprint.current
        t.memAvailable = Footprint.available
        t.memPeakProcess = Footprint.processPeak
        return t
    }

    /// 終了させられても、どこまで進んだか残るように段階ごとに書く
    private func event(_ note: String) {
        var t = trial(.event)
        t.note = note
        Self.log.notice("\(note, privacy: .public) mem=\(t.memStart ?? 0) available=\(t.memAvailable ?? 0)")
        do { try store.append(t) } catch { Self.log.error("log: \(error.localizedDescription, privacy: .public)") }
    }

    /// 合成はここから始まる Task で行い、レンダーコールバックでは行わない
    public override func synthesizeSpeechRequest(_ request: AVSpeechSynthesisProviderRequest) {
        let requested = nowMS()
        cancelCurrent()
        let feed = Feed()
        let text = SSML.plainText(request.ssmlRepresentation)
        let voice = request.voice.identifier
        var t = trial(.request)
        t.engine["voice"] = voice
        t.textID = Sample.all.first { $0.text == text }?.id
        t.note = "文字数 \(text.count)"
        store.begin(t)
        let begun = t
        let ready = DispatchSemaphore(value: 0)
        let work = Task.detached(priority: .userInitiated) { [self] in
            var t = begun
            let sampler = FootprintSampler()
            do {
                let out: SynthesisOutput
                let library = VoiceLibrary()
                let saved = library.voices.first { voice.hasSuffix($0.voiceID) }
                if saved != nil || voice.hasSuffix(Self.modelVoice) {
                    guard !text.isEmpty else { throw CocoaError(.formatting) }
                    let made: any SpeechEngine
                    if let kept = Self.engine.withLock({ $0 }) { made = kept } else {
                        event("engine-create")
                        made = try VoiceModel.make()
                        Self.engine.withLock { $0 = made }
                    }
                    t.engine.merge(made.info) { $1 }
                    if let saved {
                        t.condition = "style+reference"
                        t.engine["savedVoice"] = saved.name
                        out = try await made.synthesize(saved.request(text, reference: library.audio(saved)))
                    } else { out = try await made.synthesize(SynthesisRequest(text: text)) }
                } else if voice.hasSuffix(Self.toneVoice) {
                    t.condition = "tone"
                    let rate = Self.sampleRate
                    out = SynthesisOutput(samples: (0..<rate / 2).map { 0.2 * sin(2 * .pi * 660 * Float($0) / Float(rate)) },
                                          sampleRate: rate, loadMS: 0, synthesisMS: 0, firstPCMMS: 0)
                } else { throw CocoaError(.featureUnsupported) } // 別の声で代用しない
                try Task.checkCancellation()
                guard out.sampleRate == Self.sampleRate else { throw CocoaError(.featureUnsupported) }
                feed.append(out.samples)
                t.firstPCMMS = nowMS() - requested
                t.loadMS = out.loadMS; t.synthesisMS = out.synthesisMS; t.frontendMS = out.frontendMS
                t.breakdown = out.breakdown
                t.audioSeconds = Double(out.samples.count) / Double(out.sampleRate)
                t.sampleRate = out.sampleRate
                t.rmsDB = PCM.rmsDB(out.samples)
            } catch {
                t.outcome = error is CancellationError ? .cancelled : .failed
                t.error = error.localizedDescription
            }
            feed.end()
            ready.signal()
            t.memPeakSampled = sampler.finish()
            t.memPeakProcess = Footprint.processPeak
            t.memEnd = Footprint.current
            t.memAvailable = Footprint.available
            t.environment = await DeviceInfo.environment()
            if t.outcome == .ok {
                // 出力が終わるまで見届けて、フレーム数を対応付ける
                let expected = Int((t.audioSeconds! * Double(Self.sampleRate)).rounded())
                let limit = nowMS() + t.audioSeconds! * 1000 + 5000
                while feed.renderedFrames < expected, !Task.isCancelled, nowMS() < limit { try? await Task.sleep(for: .milliseconds(20)) }
                t.breakdown["expectedFrames"] = Double(expected)
                t.breakdown["renderedFrames"] = Double(feed.renderedFrames)
                if Task.isCancelled, feed.renderedFrames < expected { t.outcome = .cancelled }
            }
            t.breakdown["waitedFrames"] = Double(feed.waitedFrames)
            if let v = feed.firstRenderMS { t.breakdown["firstRender"] = v - requested }
            t.firstOutputBufferMS = feed.firstOutputMS.map { $0 - requested }
            do { try store.append(t) } catch { Self.log.error("log: \(error.localizedDescription, privacy: .public)") }
        }
        state.withLock { task = work; self.feed = feed }
        current.set(feed)
        // この呼び出しはレンダーの外。最初の PCM まで待ち、頭に無音が入るのを避ける。上限つき
        _ = ready.wait(timeout: .now() + 30)
    }

    public override func cancelSpeechRequest() { event("cancel"); cancelCurrent() }

    private func cancelCurrent() {
        let (old, oldFeed) = state.withLock { let r = (task, feed); task = nil; feed = nil; return r }
        old?.cancel()
        oldFeed?.end()
        current.set(nil)
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let current = current
        return { flags, _, frames, _, output, _, _ in
            let list = UnsafeMutableAudioBufferListPointer(output)
            guard let data = list[0].mData?.assumingMemoryBound(to: Float.self) else { return kAudioUnitErr_NoConnection }
            list[0].mDataByteSize = frames * 4
            guard let feed = current.tryGet() else {
                data.update(repeating: 0, count: Int(frames))
                return noErr
            }
            if feed.render(data, Int(frames)) { flags.pointee = .offlineUnitRenderAction_Complete }
            return noErr
        }
    }
}

import AVFAudio
import Foundation
import KoeCore
import SwiftUI

struct VoiceSampleError: LocalizedError { var errorDescription: String? { "文章の最初の文を短くしてください" } }

@MainActor
final class Bench: ObservableObject {
    enum Activity: Equatable { case idle, setup, preload, speaking, suite }

    @Published var model: ModelID {
        didSet { refresh() }
    }
    @AppStorage("text") var text = Sample.long.text
    /// 基準（タグ・話し方・参照音声なし）か、好みの設定か
    @Published var styled = false
    @AppStorage("tag") var tag = "[cheerful, animated]"
    @AppStorage("style") var style = "明るく元気な話し方。テンポはやや速めで、はきはきと発音する。"
    @AppStorage("seed") var seed = 11
    @Published private(set) var reference: URL?
    @Published private(set) var referenceSeconds: Double?
    /// 参照音声なしで直前に作った声と、そのときの設定。保存するとこの音声が参照音声になる
    @Published private var draft: (voice: SavedVoice, wav: Data, seconds: Double)?
    @Published private(set) var library = VoiceLibrary() {
        didSet { if KoePaths.appGroup != nil, library.voices != oldValue.voices { AVSpeechSynthesisProviderVoice.updateSpeechVoices() } }
    }
    /// 使っている保存済みの声。nil なら新しい声を探している
    @Published private(set) var selected: SavedVoice?

    @Published private(set) var activity = Activity.idle
    @Published private(set) var status = ""
    @Published private(set) var progress: Double?
    @Published private(set) var error: String?
    @Published private(set) var installed = false
    @Published private(set) var prepared = false
    @Published private(set) var loaded = false
    @Published private(set) var last: Trial?

    /// App Group は Mac から取り出せないので、アプリの領域に置く
    private static let results = KoePaths.support.appendingPathComponent("results", isDirectory: true)
    let store = ResultStore(url: results.appendingPathComponent("app.jsonl"))
    private let session = ISO8601DateFormatter().string(from: Date())
    private let player = Player()
    private var engine: (any SpeechEngine)?
    /// このプロセスで一度でもロードしたモデル。別のモデルは新しいプロセスで測る
    @Published private(set) var usedModel: ModelID?
    private var task: Task<Void, Never>?
    private static let wavFolder = KoePaths.support.appendingPathComponent("wav", isDirectory: true)

    init() {
        model = .irodori
        ModelSetup.removeMiko()
        adoptGroupResults()
        do { try VoiceLibrary.adoptAppVoices(); library = VoiceLibrary() } catch { self.error = "保存した声を移せません：\(error.localizedDescription)" }
        if let lost = store.recover() { error = "前回は \(lost.kind.rawValue) の途中で終了しました" }
        if let id = UserDefaults.standard.string(forKey: "voice"), let v = library.voices.first(where: { $0.id.uuidString == id }) { use(v) }
        refresh()
    }

    /// 以前の版が App Group に残した記録を引き継ぐ
    private func adoptGroupResults() {
        let old = KoePaths.results.appendingPathComponent("app.jsonl")
        guard old != store.url, FileManager.default.fileExists(atPath: old.path) else { return }
        let known = Set(store.load().map(\.id))
        do {
            for t in ResultStore(url: old).load() where !known.contains(t.id) { try store.append(t) }
            try FileManager.default.removeItem(at: old)
        } catch { self.error = "以前の記録を引き継げません：\(error.localizedDescription)" }
    }

    var needsRestart: Bool { usedModel != nil && usedModel != model }
    var canRun: Bool { activity == .idle && installed && !needsRestart }

    private var preparedKey: String { "prepared-\(model.rawValue)" }
    /// OS かアプリの配置が変わると Core ML の準備結果は使えないことがある
    private var preparedValue: String { ProcessInfo.processInfo.operatingSystemVersionString + Bundle.main.bundlePath }

    func refresh() {
        installed = ModelSetup.isInstalled(model)
        prepared = installed && UserDefaults.standard.string(forKey: preparedKey) == preparedValue
    }

    // MARK: 記録

    private func trial(_ kind: TrialKind, _ sample: String? = nil, index: Int? = nil) -> Trial {
        var t = Trial(session: session, route: .app, model: model.rawValue, kind: kind)
        t.condition = condition
        t.textID = sample
        t.index = index
        t.pid = getpid()
        t.processAgeMS = DeviceInfo.processAgeMS
        t.memStart = Footprint.current
        t.environment = DeviceInfo.environment()
        if usesStyle {
            t.engine["seed"] = "\(seed)"; t.engine["tag"] = tag; t.engine["style"] = style
            if let referenceSeconds { t.engine["referenceSeconds"] = String(format: "%.2f", referenceSeconds) }
        } else if model == .irodori { t.engine["seed"] = "11" }
        return t
    }

    private func save(_ trial: Trial) {
        var t = trial
        t.memPeakProcess = Footprint.processPeak
        t.memEnd = Footprint.current
        t.memAvailable = Footprint.available
        do { try store.append(t) } catch { self.error = "保存できません：\(error.localizedDescription)" }
        if t.kind != .event { last = t }
        if Self.verbose, let d = try? JSONEncoder().encode(t) { print("KOE " + String(decoding: d, as: UTF8.self)); fflush(stdout) }
    }

    private var usesStyle: Bool { styled && model == .irodori }
    private var condition: String {
        guard usesStyle else { return "baseline" }
        return reference == nil ? "style" : "style+reference"
    }

    private func request(_ text: String) -> SynthesisRequest {
        guard usesStyle else { return SynthesisRequest(text: text) }
        return SynthesisRequest(text: tag + text, style: style, seed: UInt32(clamping: seed), reference: reference)
    }

    private func currentEngine() throws -> any SpeechEngine {
        if let engine { return engine }
        let made = try ModelSetup.engine(model)
        engine = made
        usedModel = model
        return made
    }

    // MARK: 1試行

    @discardableResult
    private func measure(_ kind: TrialKind, text: String, id: String?, index: Int? = nil, play: Bool = false,
                         explore: Bool = false, cancelAfter: Double? = nil) async -> Outcome {
        var t = trial(kind, id, index: index)
        let sampler = FootprintSampler()
        store.begin(t)
        // ここが要求の時点。エンジンの初期化も待ち時間に含める
        let requested = nowMS()
        let used = (seed: seed, tag: tag, style: style)
        var output: SynthesisOutput?
        do {
            let engine = try currentEngine()
            t.engine.merge(engine.info) { $1 }
            let requests = explore ? VoiceSample.candidates(text).map(request) : [request(text)]
            let called = nowMS()
            let work = Task {
                try await withLimit(seconds: 120) {
                    for r in requests {
                        let out = try await engine.synthesize(r)
                        if !explore || out.breakdown["segments"] == 1 { return out }
                    }
                    throw VoiceSampleError()
                }
            }
            let result: SynthesisOutput = try await withTaskCancellationHandler {
                if let cancelAfter {
                    try? await Task.sleep(for: .milliseconds(cancelAfter))
                    let at = nowMS()
                    work.cancel()
                    defer { t.breakdown["cancelLatency"] = nowMS() - at }
                    return try await work.value
                }
                return try await work.value
            } onCancel: { work.cancel() }
            let done = nowMS()
            output = result
            t.completeMS = done - requested
            // エンジン側は合成の呼び出しが起点なので、要求からの差を足す
            t.firstPCMMS = called - requested + result.firstPCMMS
            t.loadMS = result.loadMS
            t.synthesisMS = result.synthesisMS
            t.frontendMS = result.frontendMS
            t.breakdown.merge(result.breakdown) { $1 }
            t.audioSeconds = Double(result.samples.count) / Double(result.sampleRate)
            t.sampleRate = result.sampleRate
            t.rmsDB = PCM.rmsDB(result.samples)
            loaded = true
        } catch is CancellationError {
            t.outcome = .cancelled
        } catch {
            t.outcome = error is TimeoutError ? .timeout : .failed
            t.error = error.localizedDescription
            self.error = error.localizedDescription
        }
        t.memPeakSampled = sampler.finish()
        if let output, play, !Task.isCancelled {
            do {
                status = "再生中"
                let timing = try await player.play(output.samples, sampleRate: output.sampleRate, gain: PCM.gain(output.samples))
                t.playRequestMS = timing.requested - requested
                t.firstOutputBufferMS = timing.firstBuffer.map { $0 - requested }
                if !timing.finished { t.note = "再生を途中で停止" }
            } catch {
                t.note = "再生できません：\(error.localizedDescription)"
                self.error = t.note
            }
        }
        save(t)
        if let output, usesStyle, reference == nil, output.breakdown["segments"] == 1 {
            draft = (SavedVoice(name: "", seed: used.seed, tag: used.tag, style: used.style), PCM.wav(output.samples, sampleRate: output.sampleRate), t.audioSeconds ?? 0)
        }
        if let output, let id { keep(output, id: id) }
        return t.outcome
    }

    /// 聴き比べ用。本来のサンプルレートのまま、計測の外で書く
    private func keep(_ output: SynthesisOutput, id: String) {
        try? FileManager.default.createDirectory(at: Self.wavFolder, withIntermediateDirectories: true)
        let name = Self.recording(model, id, condition)
        try? PCM.wav(output.samples, sampleRate: output.sampleRate).write(to: Self.wavFolder.appendingPathComponent(name), options: .atomic)
    }

    static func recording(_ model: ModelID, _ id: String, _ condition: String) -> String { "\(model.rawValue)-\(id)-\(condition).wav" }

    // MARK: 操作

    private func start(_ activity: Activity, _ work: @escaping @MainActor () async -> Void) {
        guard self.activity == .idle else { return }
        self.activity = activity
        error = nil
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            await work()
            UIApplication.shared.isIdleTimerDisabled = false
            self.activity = .idle
            self.status = ""
            self.progress = nil
            self.refresh()
        }
    }

    func stop() {
        task?.cancel()
        player.stop()
    }

    func setup() { start(.setup) { await self.runSetup() } }

    private func runSetup() async {
        var t = trial(.prepare)
        store.begin(t)
        let start = nowMS()
        do {
            let model = model
            try await ModelSetup.install(model) { stage, value in
                Task { @MainActor in if self.activity == .setup { self.status = stage; self.progress = value } }
            }
            t.breakdown["install"] = nowMS() - start
            progress = nil
            status = "端末向けに変換中"
            refresh()
            // Core ML の端末向けの変換はここで済ませ、初回計測に混ぜない。3つの入力で使う形をすべて通す
            let compile = nowMS()
            let engine = try currentEngine()
            t.engine = engine.info.merging(ModelSetup.sizes(model)) { $1 }
            _ = try await engine.prepare()
            for sample in Sample.all { _ = try await engine.synthesize(SynthesisRequest(text: sample.text)) }
            t.breakdown["compile"] = nowMS() - compile
            await engine.release()
            loaded = false
            UserDefaults.standard.set(preparedValue, forKey: preparedKey)
        } catch {
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            t.outcome = cancelled ? .cancelled : .failed
            t.error = error.localizedDescription
            if !cancelled { self.error = error.localizedDescription }
        }
        save(t)
    }

    func preload() { start(.preload) { await self.runPreload(.preload) } }

    @discardableResult
    private func runPreload(_ kind: TrialKind) async -> Bool {
        status = kind == .reload ? "再ロード" : "事前ロード"
        var t = trial(kind)
        store.begin(t)
        let sampler = FootprintSampler()
        do {
            let engine = try currentEngine()
            t.engine.merge(engine.info) { $1 }
            t.loadMS = try await withLimit(seconds: 180) { try await engine.prepare() }
            loaded = true
        } catch {
            t.outcome = error is CancellationError ? .cancelled : error is TimeoutError ? .timeout : .failed
            t.error = error.localizedDescription
            if t.outcome != .cancelled { self.error = error.localizedDescription }
        }
        t.memPeakSampled = sampler.finish()
        t.memAfterLoad = Footprint.current
        save(t)
        return t.outcome == .ok
    }

    func speak() {
        start(.speaking) {
            self.status = "合成中"
            // 声を探す間は1つの声で読める範囲だけにする。保存した声なら全文を読む
            let explore = self.usesStyle && self.reference == nil
            let sample = explore ? nil : Sample.all.first { $0.text == self.text }
            // このプロセスで初めてのロードなら、初回として分けて記録する
            await self.measure(self.usedModel == nil ? .cold : .single, text: self.text, id: sample?.id, play: true, explore: explore)
        }
    }

    func runSuite() { start(.suite) { await self.suite() } }

    private func suite() async {
        let repeats = Self.argument("repeats").flatMap(Int.init) ?? 10
        let total = Double(Sample.all.count * repeats)
        guard await runPreload(.preload) else { return }
        for sample in Sample.all where !Task.isCancelled {
            status = "ウォームアップ"
            await measure(.warmup, text: sample.text, id: sample.id)
        }
        var done = 0.0
        for sample in Sample.all {
            for i in 0..<repeats {
                if Task.isCancelled { return }
                status = "\(sample.id) \(i + 1)/\(repeats)"
                progress = done / total
                await measure(.continuous, text: sample.text, id: sample.id, index: i)
                done += 1
            }
        }
        progress = nil
        // 停止と、その直後の次の要求
        for i in 0..<3 where !Task.isCancelled {
            status = "停止と再開 \(i + 1)/3"
            await measure(.cancel, text: Sample.long.text, id: "long", index: i, cancelAfter: 30)
            await measure(.afterCancel, text: Sample.short.text, id: "short", index: i)
        }
        // 実使用に近い、間隔を空けた短文
        for i in 0..<3 where !Task.isCancelled {
            status = "間隔を空けた再生 \(i + 1)/3"
            try? await Task.sleep(for: .seconds(8))
            if Task.isCancelled { return }
            await measure(.interval, text: Sample.short.text, id: "short", index: i, play: true)
        }
        if Task.isCancelled { return }
        status = "解放"
        var t = trial(.release)
        await engine?.release()
        loaded = false
        try? await Task.sleep(for: .seconds(2))
        t.note = "解放の2秒後の値を memEnd に記録"
        save(t)
        await runPreload(.reload)
        status = ""
    }

    // MARK: 声を探す・保存する

    /// seed を引き直して、いまの文章を読む
    func tryAnother() {
        let running = activity == .speaking ? task : nil
        if running != nil { stop() }
        Task {
            await running?.value
            guard canRun else { return }
            use(nil)
            seed = Int.random(in: 0...999_999)
            speak()
        }
    }

    /// 聴いた設定のままのときだけ保存できる。保存済みの声では、話し方とタグの変更を上書きする
    var canSave: Bool {
        guard activity == .idle else { return false }
        if let selected { return selected.tag != tag || selected.style != style }
        guard let v = draft?.voice else { return false }
        return v.seed == seed && v.tag == tag && v.style == style
    }

    func saveVoice() {
        guard canSave else { return }
        edit {
            if var v = selected {
                v.tag = tag; v.style = style
                try library.update(v)
                selected = v
            } else if let draft {
                guard (1...30).contains(draft.seconds) else { error = "読み上げが1〜30秒になる文章で作ってください"; return }
                var v = draft.voice
                v.name = library.nextName
                try library.add(v, wav: draft.wav)
                use(v)
            }
        }
    }

    func use(_ v: SavedVoice?) {
        selected = v
        UserDefaults.standard.set(v?.id.uuidString, forKey: "voice")
        reference = v.map(library.audio)
        referenceSeconds = reference.flatMap { try? AVAudioFile(forReading: $0) }.map { Double($0.length) / $0.fileFormat.sampleRate }
        if let v { seed = v.seed; tag = v.tag; style = v.style }
    }

    func rename(_ v: SavedVoice, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        edit {
            var v = v
            v.name = name
            try library.update(v)
            if selected?.id == v.id { selected?.name = name }
        }
    }

    func remove(_ v: SavedVoice) {
        edit {
            try library.remove(v)
            if selected?.id == v.id { use(nil) }
        }
    }

    private func edit(_ work: () throws -> Void) {
        error = nil
        do { try work() } catch { self.error = "保存できません：\(error.localizedDescription)" }
    }

    /// 選んだ音声ファイルをアプリ内へ複製し、保存した声に加える
    func importVoice(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let source = try AVAudioFile(forReading: url)
            let seconds = Double(source.length) / source.fileFormat.sampleRate
            guard (1...30).contains(seconds) else { error = "音声は1〜30秒にしてください"; return }
            let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length))!
            try source.read(into: buffer)
            let count = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
            let data = buffer.floatChannelData!
            let mono = (0..<count).map { i in (0..<channels).reduce(Float(0)) { $0 + data[$1][i] } / Float(channels) }
            let v = SavedVoice(name: library.nextName, seed: seed, tag: tag, style: style)
            try library.add(v, wav: PCM.wav(mono, sampleRate: Int(source.processingFormat.sampleRate)))
            error = nil
            use(v)
        } catch { self.error = "音声を読めません：\(error.localizedDescription)" }
    }

    /// 計測結果だけを書き出す。音声は含めない
    func export() -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("koe-export")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let logs = ((try? FileManager.default.contentsOfDirectory(at: Self.results, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }
        let trials = logs.flatMap { ResultStore(url: $0).load() }.sorted { $0.date < $1.date }
        let csv = folder.appendingPathComponent("koe-results.csv"), md = folder.appendingPathComponent("koe-summary.md")
        try? CSV.text(trials).write(to: csv, atomically: true, encoding: .utf8)
        try? SummaryRow.markdown(trials).write(to: md, atomically: true, encoding: .utf8)
        return [csv, md] + logs
    }

    // MARK: Mac からの自動実行（devicectl の起動引数）

    static func argument(_ name: String) -> String? { UserDefaults.standard.string(forKey: name) }
    static let verbose = argument("auto") != nil
    private var autoStarted = false

    /// 声を引く → 保存 → 保存した声で別の文を読む、を通しで確かめる。終わったら元の設定に戻す
    private func checkVoices() async {
        let before = (text, seed, tag, style, selected)
        styled = true
        use(nil)
        text = Sample.long.text
        seed = Int.random(in: 0...999_999)
        speak(); await task?.value
        saveVoice()
        if let v = selected {
            text = Sample.short.text
            speak(); await task?.value
            let reloaded = VoiceLibrary().voices.contains(v)
            print("KOE-VOICE \(v.name) seed=\(v.seed) 参照=\(referenceSeconds ?? 0)秒 条件=\(last?.condition ?? "") 結果=\(last?.outcome.rawValue ?? "") 保存=\(reloaded)")
            if !reloaded || last?.condition != "style+reference" || last?.outcome != .ok { error = error ?? "保存した声を使えていない" }
            remove(v)
        } else { error = error ?? "保存できない" }
        (text, seed, tag, style) = (before.0, before.1, before.2, before.3)
        if let v = before.4 { use(v) }
    }

    /// `-auto setup|cold|suite|voice [-styled YES]`。終わったらプロセスも終える
    func runAutomatically() {
        guard !autoStarted, let auto = Self.argument("auto") else { return }
        autoStarted = true
        if let m = Self.argument("benchModel").flatMap(ModelID.init) { model = m }
        styled = UserDefaults.standard.bool(forKey: "styled")
        if auto == "voice" {
            Task { await checkVoices(); print("KOE-END \(error ?? "ok")"); fflush(stdout); exit(error == nil ? 0 : 1) }
            return
        }
        start(auto == "setup" ? .setup : .suite) {
            switch auto {
            case "setup": await self.runSetup()
            case "cold": await self.measure(.cold, text: Sample.short.text, id: "short", play: true)
            case "suite": await self.suite()
            default: self.error = "不明な -auto: \(auto)"
            }
            print("KOE-END \(self.error ?? "ok")"); fflush(stdout)
            exit(self.error == nil ? 0 : 1)
        }
    }
}

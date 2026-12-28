import AVFAudio
import KoeCore
import SwiftUI
import os

/// 標準 API だけで別アプリから呼ぶ。モデルも SDK も含まない
@main
struct CallerApp: App {
    @StateObject private var caller = Caller()
    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 16) {
                Text(caller.status).font(.headline)
                ScrollView {
                    ForEach(caller.voices, id: \.identifier) { v in
                        HStack {
                            Text(v.name)
                            Spacer()
                            Button("読む") { caller.run(v.identifier, 1, [Sample.long]) }
                            Button("計測") { caller.run(v.identifier, 10, Sample.all, cancel: true) }
                        }.disabled(caller.busy).buttonStyle(.bordered)
                    }
                }
                Button("声の一覧を更新") { caller.reload() }.buttonStyle(.bordered).disabled(caller.busy)
                Button("停止") { caller.stop() }.buttonStyle(.bordered)
                ShareLink("結果を共有", item: caller.store.url).disabled(caller.busy)
                ScrollView { Text(caller.lines.joined(separator: "\n")).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading) }
            }.padding(20).tint(.black).preferredColorScheme(.light).onAppear { caller.runAutomatically() }
        }
    }
}

@MainActor
final class Caller: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var voices: [AVSpeechSynthesisVoice] = []
    func reload() { voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.identifier.hasPrefix("local.watashi.koe.") } }
    @Published var status = "待機"
    @Published var lines: [String] = []
    @Published var busy = false
    let store = ResultStore(url: URL.documentsDirectory.appendingPathComponent("caller.jsonl"))
    private let session = ISO8601DateFormatter().string(from: Date())
    private let synthesizer = AVSpeechSynthesizer()
    private var requested = 0.0, started: Double?
    private var finish: CheckedContinuation<Bool, Never>?
    private var task: Task<Void, Never>?
    private var leftForeground = false
    /// 画面を消した状態で測る。自動ロックを止めない
    private var background = false

    override init() { super.init(); synthesizer.delegate = self; store.recover()
        reload()
        NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.reload() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.leftForeground = true }
        }
    }

    func run(_ id: String, _ count: Int, _ samples: [Sample] = [Sample.short], cancel: Bool = false) {
        busy = true
        task = Task { await work(id, count, samples, cancel); busy = false }
    }
    func stop() { task?.cancel(); synthesizer.stopSpeaking(at: .immediate) }

    private func work(_ id: String, _ count: Int, _ samples: [Sample], _ cancel: Bool) async {
        for sample in samples { for i in 0..<count where !Task.isCancelled {
            if await !speak(id, sample, index: i, kind: .request) { return }
            try? await Task.sleep(for: .seconds(1))
        } }
        guard cancel, !Task.isCancelled else { return }
        _ = await speak(id, Sample.long, index: 0, kind: .cancel, stopAfter: 1500)
        _ = await speak(id, Sample.short, index: 0, kind: .afterCancel)
    }

    /// 声が一覧にないときは失敗にし、純正音声で代用しない
    private func speak(_ id: String, _ sample: Sample, index: Int, kind: TrialKind, stopAfter: Int? = nil) async -> Bool {
        var t = Trial(session: session, route: .caller, model: id.contains("irodori") ? "irodori" : "miko", kind: kind)
        t.condition = id.hasSuffix("tone") ? "tone" : id.contains(".voice.") ? "style+reference" : "baseline"
        t.textID = sample.id; t.index = index; t.pid = getpid()
        t.environment = DeviceInfo.environment()
        // OS は「拡張の Bundle ID.」を識別子の前に付ける
        let owner = "local.watashi.koe.\(t.model)."
        guard let voice = AVSpeechSynthesisVoice.speechVoices().first(where: { $0.identifier == owner + id || $0.identifier == id }) else {
            t.outcome = .failed; t.error = "声が一覧にない"
            finishTrial(t); return false
        }
        t.engine["voice"] = voice.identifier
        store.begin(t)
        let utterance = AVSpeechUtterance(string: sample.text)
        utterance.voice = voice
        status = "\(voice.name) \(index + 1)"
        // 自動ロックで一時停止すると計測が壊れる
        UIApplication.shared.isIdleTimerDisabled = !background
        leftForeground = UIApplication.shared.applicationState != .active
        t.engine["otherAudioAtStart"] = AVAudioSession.sharedInstance().isOtherAudioPlaying ? "yes" : "no"
        t.engine["lockedAtStart"] = UIApplication.shared.isProtectedDataAvailable ? "no" : "yes"
        started = nil
        requested = nowMS()
        let watchdog = Task { try await Task.sleep(for: .seconds(60)); self.finish?.resume(returning: false); self.finish = nil; self.synthesizer.stopSpeaking(at: .immediate) }
        let stopper = stopAfter.map { ms in Task { try await Task.sleep(for: .milliseconds(ms)); self.synthesizer.stopSpeaking(at: .immediate) } }
        let memory = SystemMemorySampler()
        let completed = await withCheckedContinuation { finish = $0; synthesizer.speak(utterance) }
        watchdog.cancel(); stopper?.cancel()
        t.completeMS = nowMS() - requested
        (t.breakdown["sysUsedBefore"], t.breakdown["sysUsedMax"]) = memory.finish()
        t.breakdown["sysTotal"] = Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576
        // 読み上げ中だけ音楽の音量を下げ、終わったら戻す
        if background { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        t.engine["otherAudioAtEnd"] = AVAudioSession.sharedInstance().isOtherAudioPlaying ? "yes" : "no"
        t.engine["appState"] = ["active", "inactive", "background"][UIApplication.shared.applicationState.rawValue]
        t.engine["locked"] = UIApplication.shared.isProtectedDataAvailable ? "no" : "yes"
        // didStart は OS の通知。実際に音が出た時刻ではない
        t.playRequestMS = 0
        t.engine["leftForeground"] = leftForeground ? "yes" : "no"
        t.firstOutputBufferMS = started.map { $0 - requested }
        t.note = "firstOutputBufferMS は didStart の通知時刻"
        t.outcome = completed ? .ok : stopAfter != nil ? .cancelled : .failed
        if !completed && stopAfter == nil { t.error = "didFinish が来ない" }
        finishTrial(t)
        return completed || stopAfter != nil
    }

    private func finishTrial(_ t: Trial) {
        try? store.append(t)
        lines.insert("\(t.model) \(t.condition) \(t.kind.rawValue) \(t.textID ?? "") \(t.outcome.rawValue) start=\(Int(t.firstOutputBufferMS ?? -1)) end=\(Int(t.completeMS ?? -1)) \(t.error ?? "")", at: 0)
        status = lines[0]
        if UserDefaults.standard.string(forKey: "auto") != nil { print("CALLER " + lines[0]); fflush(stdout) }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        let at = nowMS(); Task { @MainActor in self.started = at }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { end(true) }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { end(false) }
    nonisolated private func end(_ ok: Bool) { Task { @MainActor in self.finish?.resume(returning: ok); self.finish = nil } }

    /// 画面が消えるのを待ってから、短文・数字・長文を順に頼む。待つ間と要求の合間は、背景実行の猶予で起きておく
    private func workInBackground(_ id: String, _ count: Int) async {
        background = true
        UIApplication.shared.isIdleTimerDisabled = false
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        } catch { print("CALLER session \(error.localizedDescription)") }
        print("CALLER-WAIT 画面が消えるのを待つ"); fflush(stdout)
        var token = UIBackgroundTaskIdentifier.invalid
        let observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let next = UIApplication.shared.beginBackgroundTask()
                UIApplication.shared.endBackgroundTask(token)
                token = next
            }
        }
        for voice in id.split(separator: ",").map(String.init) { for sample in Sample.all { for i in 0..<count {
            try? await Task.sleep(for: .seconds(2))
            // ロックを確認できるまで頼まない。端末の保護は、画面が消えてから少し遅れてかかる
            while UIApplication.shared.applicationState != .background || UIApplication.shared.isProtectedDataAvailable {
                try? await Task.sleep(for: .milliseconds(200))
            }
            let next = UIApplication.shared.beginBackgroundTask()
            UIApplication.shared.endBackgroundTask(token)
            token = next
            _ = await speak(voice, sample, index: i, kind: .request)
        } } }
        NotificationCenter.default.removeObserver(observer)
        UIApplication.shared.endBackgroundTask(token)
    }

    /// `-auto <声の識別子> [-text short|numbers|long|all] [-count N] [-cancel YES] [-background YES]`
    func runAutomatically() {
        guard let id = UserDefaults.standard.string(forKey: "auto") else { return }
        if id == "list" { print("CALLER " + AVSpeechSynthesisVoice.speechVoices().filter { $0.identifier.contains("watashi") }.map { "\($0.name)=\($0.identifier)" }.joined(separator: ",")); exit(0) }
        let text = UserDefaults.standard.string(forKey: "text") ?? "short"
        if UserDefaults.standard.bool(forKey: "background") {
            Task { await workInBackground(id, max(1, UserDefaults.standard.integer(forKey: "count"))); print("CALLER-END"); exit(0) }
            return
        }
        Task { await work(id, max(1, UserDefaults.standard.integer(forKey: "count")), Sample.all.filter { text == "all" || $0.id == text }, UserDefaults.standard.bool(forKey: "cancel")); print("CALLER-END"); exit(0) }
    }
}

/// 端末全体で使用中のメモリ（ファイルの写しを除く。MiB）。ほかのアプリの分も含む参考値で、physical footprint とは別の指標
final class SystemMemorySampler: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (max: 0.0, stop: false))
    private let before: Double

    init() {
        before = Self.used()
        let first = before
        state.withLock { $0.max = first }
        Thread.detachNewThread { [state] in
            while !state.withLock({ $0.stop }) {
                let now = Self.used()
                state.withLock { $0.max = Swift.max($0.max, now) }
                usleep(20_000)
            }
        }
    }
    func finish() -> (Double, Double) { (before, state.withLock { $0.stop = true; return $0.max }) }

    static func used() -> Double {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(UInt64(info.internal_page_count) + UInt64(info.wire_count) + UInt64(info.compressor_page_count)) * Double(vm_kernel_page_size) / 1_048_576
    }
}

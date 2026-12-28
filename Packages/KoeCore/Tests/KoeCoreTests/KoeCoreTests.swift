import XCTest
@testable import KoeCore

final class KoeCoreTests: XCTestCase {
    private func trial(_ kind: TrialKind, ms: Double? = nil, seconds: Double? = 2, outcome: Outcome = .ok) -> Trial {
        var t = Trial(session: "s", route: .app, model: "miko", kind: kind)
        t.textID = "short"; t.synthesisMS = ms; t.audioSeconds = seconds; t.outcome = outcome
        return t
    }

    private func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }

    func testRTFExcludesLoadAndGuardsEmptyAudio() {
        var t = trial(.cold, ms: 100)
        t.loadMS = 5000
        XCTAssertEqual(t.rtf!, 0.05, accuracy: 1e-9)
        XCTAssertNil(trial(.cold, ms: 100, seconds: 0).rtf)
        XCTAssertNil(trial(.cold).rtf)
    }

    func testStats() {
        XCTAssertNil(Stats([]))
        XCTAssertEqual(Stats([3, 1, 2])!.median, 2)
        XCTAssertEqual(Stats([4, 1, 2, 3])!.median, 2.5)
        XCTAssertEqual(Stats([4, 1])!.max, 4)
    }

    func testSummarySeparatesColdAndCountsFailures() {
        let rows = SummaryRow.rows([trial(.cold, ms: 900), trial(.continuous, ms: 100), trial(.continuous, ms: 200),
                                    trial(.continuous, ms: 9999, outcome: .failed), trial(.cancel, outcome: .cancelled),
                                    trial(.cancel, ms: 10), trial(.event)])
        XCTAssertEqual(rows.count, 3)
        let continuous = rows.first { $0.key.kind == .continuous }!
        XCTAssertEqual([continuous.successes, continuous.attempts], [2, 3])
        XCTAssertEqual(continuous.synthesis, Stats([100, 200]))
        let cancel = rows.first { $0.key.kind == .cancel }!
        XCTAssertEqual([cancel.successes, cancel.attempts], [1, 2])
    }

    func testStoreAppendsAndSkipsBrokenLine() throws {
        let store = ResultStore(url: try folder().appendingPathComponent("r.jsonl"))
        try store.append(trial(.single, ms: 1))
        let h = try FileHandle(forWritingTo: store.url)
        try h.seekToEnd(); try h.write(contentsOf: Data("{\"broken\n".utf8)); try h.close()
        try store.append(trial(.single, ms: 2))
        XCTAssertEqual(store.load().map(\.synthesisMS), [1, 2])
    }

    func testRecoverMarksTerminatedOnce() throws {
        let store = ResultStore(url: try folder().appendingPathComponent("r.jsonl"))
        store.begin(trial(.cold))
        XCTAssertEqual(store.recover()?.outcome, .terminated)
        XCTAssertNil(store.recover())
        store.begin(trial(.cold)); try store.append(trial(.cold, ms: 1))
        XCTAssertNil(store.recover())
        XCTAssertEqual(store.load().count, 2)
    }

    func testCSVEscapes() {
        var t = trial(.single, ms: 1, outcome: .failed)
        t.error = "a,\"b\"\nc"
        let csv = CSV.text([t])
        XCTAssertTrue(csv.contains("\"a,\"\"b\"\"\nc\""))
        XCTAssertEqual(CSV.header.count, CSV.text([trial(.single)]).split(separator: "\n")[1].split(separator: ",", omittingEmptySubsequences: false).count)
    }

    func testSSML() {
        XCTAssertEqual(SSML.plainText("<speak>次、右です。</speak>"), "次、右です。")
        XCTAssertEqual(SSML.plainText("<speak><prosody rate=\"1\">A&amp;B<break time=\"1s\"/>C</prosody></speak>"), "A&BC")
        XCTAssertEqual(SSML.plainText("<speak><s>一</s><s>二</s></speak>"), "一\n二")
        XCTAssertEqual(SSML.plainText("<speak><sub alias=\"メートル\">m</sub>先</speak>"), "メートル先")
        XCTAssertEqual(SSML.plainText("素の文"), "素の文")
        XCTAssertEqual(SSML.plainText("<speak>壊れ"), "")
    }

    func testWAVRoundTripAndGain() {
        let s: [Float] = [0, 0.5, -0.5, 1]
        let r = PCM.read(wav: PCM.wav(s, sampleRate: 22050))!
        XCTAssertEqual(r.sampleRate, 22050)
        for (a, b) in zip(r.samples, s) { XCTAssertEqual(a, b, accuracy: 1e-4) }
        XCTAssertLessThanOrEqual(PCM.gain([0.001, 0.9], targetDB: 0) * 0.9, 0.9901)
        XCTAssertEqual(PCM.gain([]), 1)
    }

    func testLimitTimesOutAndPropagatesCancel() async throws {
        do {
            _ = try await withLimit(seconds: 0.05) { try await Task.sleep(for: .seconds(5)); return 1 }
            XCTFail()
        } catch { XCTAssertTrue(error is TimeoutError) }
        let task = Task { try await withLimit(seconds: 5) { try await Task.sleep(for: .seconds(5)); return 1 } }
        try await Task.sleep(for: .milliseconds(30)); task.cancel()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        let v = try await withLimit(seconds: 5) { 7 }
        XCTAssertEqual(v, 7)
    }

    /// 声を探す範囲は、文の終わりで切った長いものから試す
    func testVoiceSampleCandidates() {
        XCTAssertEqual(VoiceSample.candidates("次、右です。").first, "次、右です。")
        let long = VoiceSample.candidates(Sample.long.text)
        XCTAssertEqual(long.first, "次の分岐まで、あと300メートルです。分岐を左に進むと、しばらく平坦な道が続きます。")
        XCTAssertEqual(long[1], "次の分岐まで、あと300メートルです。")
        XCTAssertTrue(VoiceSample.candidates(String(repeating: "あ", count: 200)).map(\.count) == [40, 20])
        XCTAssertTrue(VoiceSample.candidates("  \n").isEmpty)
    }
}

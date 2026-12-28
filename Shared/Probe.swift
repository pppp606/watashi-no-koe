import AVFAudio
import Foundation
import KoeCore
import UIKit
import os

/// 対象プロセスの physical footprint
enum Footprint {
    static func read() -> (current: Double, peak: Double)? {
        var info = task_vm_info_data_t()
        let size = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: size) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard status == KERN_SUCCESS else { return nil }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }
    static var current: Double? { read()?.current }
    /// プロセス開始からの最大値（カーネルの記録）。サンプリングの取り逃しがない
    static var processPeak: Double? { read()?.peak }
    /// 終了させられるまでの残り。current との和がこのプロセスの上限の目安
    static var available: Double { Double(os_proc_available_memory()) / 1_048_576 }
}

/// 5 ms ごとの観測最大値
final class FootprintSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak = Footprint.current ?? 0
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "koe.footprint", qos: .userInteractive))
    init() {
        timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
    }
    deinit { timer.cancel() }
    private func sample() { if let v = Footprint.current { lock.withLock { peak = max(peak, v) } } }
    func finish() -> Double { timer.cancel(); sample(); return lock.withLock { peak } }
}

enum DeviceInfo {
    private static func processInfo() -> kinfo_proc? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        return sysctl(&mib, 4, &info, &size, nil, 0) == 0 ? info : nil
    }
    static var debuggerAttached: Bool { (processInfo()?.kp_proc.p_flag ?? 0) & P_TRACED != 0 }
    static var processAgeMS: Double? {
        guard let t = processInfo()?.kp_proc.p_starttime else { return nil }
        return (Date().timeIntervalSince1970 - Double(t.tv_sec) - Double(t.tv_usec) / 1e6) * 1000
    }
    static var machine: String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var bytes = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &bytes, &size, nil, 0)
        return String(cString: bytes)
    }

    @MainActor static func environment() -> [String: String] {
        let p = ProcessInfo.processInfo, d = UIDevice.current
        d.isBatteryMonitoringEnabled = true
        #if DEBUG
        let build = "Debug"
        #else
        let build = "Release"
        #endif
        #if targetEnvironment(simulator)
        let target = "simulator"
        #else
        let target = "device"
        #endif
        let session = AVAudioSession.sharedInstance()
        return ["machine": machine, "target": target, "os": p.operatingSystemVersionString, "build": build,
                "debugger": debuggerAttached ? "yes" : "no",
                "thermal": ["nominal", "fair", "serious", "critical"][min(3, p.thermalState.rawValue)],
                "lowPower": p.isLowPowerModeEnabled ? "on" : "off",
                "power": ["unknown", "battery", "charging", "full"][min(3, d.batteryState.rawValue)],
                "battery": String(format: "%.0f%%", d.batteryLevel * 100),
                "audioRoute": session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+"),
                "outputLatencyMS": String(format: "%.1f", session.outputLatency * 1000)]
    }
}

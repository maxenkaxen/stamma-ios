import Foundation
import UIKit

/// Hur länge jag får vänta på riktigt. Bara tider, aldrig vad det gällde, och bara till min egen server.
@MainActor
enum Pace {
    enum Wait: String { case oppna, ikapp, svar, bild, prat, samtal }
    struct Row: Sendable, Equatable {
        let vad: String
        let ms: Int
    }
    private(set) static var rows: [Row] = []
    private static var seen = false

    static func add(_ wait: Wait, since start: Date, now: Date = Date()) {
        let took = now.timeIntervalSince(start)
        guard took >= 0, took < 120, rows.count < 40 else { return }
        rows.append(Row(vad: wait.rawValue, ms: Int(took * 1000)))
    }

    static func take() -> [Row] {
        defer { rows = [] }
        return rows
    }

    /// Från att man tryckte på ikonen tills samtalet syns.
    static func opened() {
        guard !seen else { return }
        seen = true
        // iOS kan ha startat appen i förväg, utan att någon väntade.
        guard ProcessInfo.processInfo.environment["ActivePrewarm"] != "1", UIApplication.shared.applicationState != .background,
              let start = started, Date().timeIntervalSince(start) < 12 else { return }
        add(.oppna, since: start)
    }

    private static var started: Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0 else { return nil }
        let time = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000)
    }
}

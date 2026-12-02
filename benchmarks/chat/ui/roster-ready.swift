import Darwin
import Foundation

// The simulator app is a process on the host kernel. Read its actual start time;
// the app's existing probe records wall time when Home first has nonempty ready rows.
enum ProbeError: Error { case invalidArguments, missingProcess, missingReadyRoster }

@main
struct RosterReady {
    static func main() throws {
        guard CommandLine.arguments.count == 3, let pid = Int32(CommandLine.arguments[1]) else {
            throw ProbeError.invalidArguments
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { throw ProbeError.missingProcess }
        let started = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        let log = URL(fileURLWithPath: CommandLine.arguments[2])
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while ContinuousClock.now < deadline {
            if let bytes = try? Data(contentsOf: log) {
                for line in bytes.split(separator: 10) {
                    guard let fields = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                          fields["point"] as? String == "launch.home_first_frame",
                          let wall = fields["wall"] as? String, let date = formatter.date(from: wall),
                          date.timeIntervalSince1970 >= started else { continue }
                    print((date.timeIntervalSince1970 - started) * 1000)
                    return
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw ProbeError.missingReadyRoster
    }
}

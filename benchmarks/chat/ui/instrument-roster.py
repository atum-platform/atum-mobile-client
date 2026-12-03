"""Add common startup timestamps to a disposable simulator benchmark checkout."""
import sys
from pathlib import Path


def edit(path, replacements, suffix=""):
    source = path.read_text()
    for anchor, replacement in replacements:
        if source.count(anchor) != 1:
            raise ValueError(f"expected one {anchor!r} in {path.name}")
        source = source.replace(anchor, replacement)
    path.write_text(source + suffix)


app = Path(sys.argv[1]) / "ios/App"
edit(app / "AtumMobileApp.swift", [
    ("        LiveReporting.shared.start()", '        RosterBench.mark("appInit")\n        LiveReporting.shared.start()'),
    ("    }\n\n    var body: some Scene", '        RosterBench.mark("appInitialized")\n    }\n\n    var body: some Scene'),
], '''
@MainActor enum RosterBench {
    private static var first = [String: Double]()
    private static var hostCount = 0

    static func mark(_ event: String) {
        if event == "homeInit" { hostCount += 1 }
        if first[event] == nil { first[event] = Date().timeIntervalSince1970 }
    }

    static var fields: [String: String] {
        var values = first.mapValues { String($0) }
        values["hostCount"] = String(hostCount)
        return values
    }
}
''')
edit(app / "Debug/ScriptedHomeHost.swift", [
    ("    init(roster: ScriptedRoster) {", '    init(roster: ScriptedRoster) {\n        RosterBench.mark("homeInit")'),
    ("        design = try! LiveDesign()", '        design = try! LiveDesign()\n        RosterBench.mark("designReady")'),
    ("        // Screenshot-only focus", '        RosterBench.mark("rowsPrepared")\n        // Screenshot-only focus'),
])
edit(app / "Home/HomeScreen.swift", [
    ("ProbeLog.mark(.homeFirstFrame)", "ProbeLog.mark(.homeFirstFrame, fields: RosterBench.fields)"),
])

import Foundation

// Runs the translated game (IslanderJS) headless on the headless host (JSHost): the page's scripts at load, then
// the frame loop for some seconds. Prints how long loading took, the frame time, and what the game reached for that
// the host does not have yet. Usage: run [seconds] [query, default ?openworld=1]
setvbuf(stdout, nil, _IOLBF, 0)
jsLenientCalls = true
JSHost.install()
// the page's query: the Open World (Islander) by default
let query = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "?openworld=1"
jsGlobal["location"]["search"] = .str(query)
jsGlobal["location"]["href"] = .str("https://dev.aqua-studios.com/editor/3-world/creator.html" + query)
JSHost.allowWrites = false     // a test run reads from the servers, never writes
if let d = FileManager.default.contents(atPath: "tools/js2swift/src/creator-body.html") { JSHost.loadBody(String(decoding: d, as: UTF8.self)) } else { print("no creator-body.html") }
print("page body loaded")
let t0 = jsNow()
let game = IslanderJS()
print("loaded: \(Int(jsNow() - t0)) ms")
let seconds = Double(CommandLine.arguments.dropFirst().first ?? "15") ?? 15
let end = Date().addingTimeInterval(seconds)
var frames = 0, busy = 0.0, worst = 0.0
while Date() < end {
    RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
    let f0 = jsNow()
    JSHost.frame(now: f0)
    let ms = jsNow() - f0
    busy += ms; worst = max(worst, ms); frames += 1
    if frames % 300 == 0 { print("frames \(frames), renders \(JSHost.renders), meshes per render \(JSHost.renders > 0 ? JSHost.meshesDrawn / JSHost.renders : 0), frame \(String(format: "%.2f", busy / Double(frames))) ms avg, \(String(format: "%.1f", worst)) worst") }
}
print("done: \(frames) frames, \(JSHost.renders) renders, \(JSHost.renders > 0 ? JSHost.meshesDrawn / JSHost.renders : 0) meshes per render, \(JSHost.fetches) fetches, frame \(String(format: "%.2f", busy / Double(max(1, frames)))) ms avg, \(String(format: "%.1f", worst)) ms worst")
print("missing from the host (count):")
for (k, n) in jsHostMissingSeen.sorted(by: { $0.value > $1.value }).prefix(80) { print("  \(k) \(n)") }
withExtendedLifetime(game) {}

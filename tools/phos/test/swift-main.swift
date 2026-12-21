// The Swift side of test/values.js: the same numbers, from PhosRuntime.swift and the examples' PhosOut.swift.
import Foundation

var out: [String: Any] = [:]
out["hash"] = [[3, -4, 9], [0, 0, 0], [-123456, 7891011, 1234], [2147483647, -2147483648, 5]].map { ph_hash($0[0], $0[1], $0[2]) }
out["noise"] = [[1.25, -3.5, 7], [0.5, 0.5, 0], [-1000.75, 333.3, 1234], [12.000001, -0.999999, 3]].map { ph_noise($0[0], $0[1], $0[2]) }
out["fbm"] = [[10.3, 4.7, 5, 1234], [-2, 3, 1, 0], [0.01, 0.02, 8, 99], [5, 5, 3.5, 1]].map { ph_fbm($0[0], $0[1], $0[2], $0[3]) }
out["height"] = [[0, 0], [100, -50], [-1500, 900], [1999, 1999]].map { Isle.height($0[0], $0[1]) }
let sem = DispatchSemaphore(value: 0)
var pixels: [UInt8] = [], size = 0
IsleMap.render { px, n in pixels = px; size = n; sem.signal() }
// render's done runs on the main queue: let it run while waiting
while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
out["map"] = [[0, 0], [256, 256], [100, 300], [511, 511], [200, 250], [300, 180]].map { p -> [Int] in let o = (p[1] * size + p[0]) * 4; return (0..<4).map { Int(pixels[o + $0]) } }
let data = try! JSONSerialization.data(withJSONObject: out)
print(String(data: data, encoding: .utf8)!)

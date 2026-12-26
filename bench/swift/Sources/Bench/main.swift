import Foundation
import PklSwift
#if canImport(Glibc)
import Glibc
#endif

struct Small: Decodable, Sendable {
    let name: String
    let replicas: Int
    let enabled: Bool
    let ratio: Double
    let tags: [String]
}
struct Item: Decodable, Sendable {
    let id: Int
    let name: String
    let enabled: Bool
    let ratio: Double
    let tags: [String]
}
struct Large: Decodable, Sendable { let items: [Item] }

struct WrongResult: Error {}

func small(_ ev: Evaluator) async throws {
    let out = try await ev.evaluateModule(source: .path("bench/data/small.pkl"), as: Small.self)
    guard out.replicas == 3, out.tags.count == 3 else { throw WrongResult() }
}

func large(_ ev: Evaluator) async throws {
    let out = try await ev.evaluateModule(source: .path("bench/data/large.pkl"), as: Large.self)
    var sum = 0
    for i in out.items { sum += i.id + i.name.utf8.count + i.tags[1].utf8.count + (i.enabled ? 1 : 0) }
    guard sum == 50_138_894 else { throw WrongResult() }
}

// CPU time of this process, without its pkl child.
func cpuMs() -> Double {
    var u = rusage()
    #if canImport(Glibc)
    getrusage(__rusage_who_t(RUSAGE_SELF.rawValue), &u)
    #else
    getrusage(RUSAGE_SELF, &u)
    #endif
    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1e3
        + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e3
}

func bench(_ workload: String, _ warmup: Int, _ n: Int, _ f: () async throws -> Void) async throws {
    for _ in 0..<warmup { try await f() }
    var samples: [Double] = []
    let cpu = cpuMs()
    let clock = ContinuousClock()
    for _ in 0..<n {
        let took = try await clock.measure { try await f() }
        samples.append(Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1e3)
    }
    let used = (cpuMs() - cpu) / Double(n)
    samples.sort()
    print("pkl-swift,\(workload),\(String(format: "%.3f", samples[n / 2]))")
    if workload == "large" { print("pkl-swift,large-cpu,\(String(format: "%.3f", used))") }
}

try await bench("start", 0, 15) {
    try await withEvaluator { try await small($0) }
}
try await withEvaluator { ev in
    try await bench("roundtrip", 500, 1000) { try await small(ev) }
}
try await withEvaluator { ev in
    try await bench("large", 5, 20) { try await large(ev) }
}

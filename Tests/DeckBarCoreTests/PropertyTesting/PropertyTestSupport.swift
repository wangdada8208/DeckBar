import Foundation
import XCTest

struct PropertyRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    // SplitMix64. Explicit sampling keeps the stream independent of Swift stdlib algorithms.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        let width = UInt64(truncatingIfNeeded: range.upperBound &- range.lowerBound) &+ 1
        guard width != 0 else { return Int(truncatingIfNeeded: next()) }
        let threshold = (0 &- width) % width
        var sample = next()
        while sample < threshold { sample = next() }
        return range.lowerBound &+ Int(truncatingIfNeeded: sample % width)
    }

    mutating func bool() -> Bool { next() & 1 == 1 }

    mutating func double(_ range: ClosedRange<Double>) -> Double {
        let fraction = Double(next() >> 11) / 9_007_199_254_740_992
        return range.lowerBound * (1 - fraction) + range.upperBound * fraction
    }

    mutating func edgeDouble(_ range: ClosedRange<Double>) -> Double {
        switch int(0...9) {
        case 0: .nan
        case 1: .infinity
        case 2: -.infinity
        case 3: 0
        case 4: range.lowerBound
        case 5: range.upperBound
        default: double(range)
        }
    }

    mutating func choose<T>(_ values: [T]) -> T {
        values[int(0...(values.count - 1))]
    }

    mutating func array<T>(_ count: ClosedRange<Int>, of element: (inout Self) -> T) -> [T] {
        (0..<int(count)).map { _ in element(&self) }
    }

    mutating func string(_ count: ClosedRange<Int> = 0...12) -> String {
        let alphabet: [Character] = Array("Abc09-é中🧪") + ["\u{0000}", "\n", "\t", "e\u{0301}", "\u{200D}"]
        return String(array(count) { $0.choose(alphabet) })
    }

    mutating func url() -> URL {
        var components = URLComponents()
        components.scheme = choose(["https", "http"])
        components.host = "example-\(int(0...10)).test"
        components.path = "/\(string())"
        return components.url!
    }
}

enum PropertyShrink {
    static func int(_ value: Int) -> [Int] {
        value == 0 ? [] : [0, value / 2].filter { $0 != value }
    }

    static func double(_ value: Double) -> [Double] {
        if value.isNaN { return [0] }
        if value.isInfinite { return [0, value.sign == .minus ? -1 : 1] }
        if value == 0 { return [] }
        return abs(value) <= 1 ? [0] : [0, value / 2]
    }

    static func string(_ value: String) -> [String] {
        array(Array(value)).map { String($0) }
    }

    static func array<T>(_ values: [T]) -> [[T]] {
        guard !values.isEmpty else { return [] }
        // Try deleting large spans first, then each individual element.
        let midpoint = values.count / 2
        return [[], Array(values.prefix(midpoint)), Array(values.suffix(midpoint))]
            + values.indices.map { index in
                var smaller = values
                smaller.remove(at: index)
                return smaller
            }
    }
}

private struct PropertyCases {
    var visited: Set<String> = []
    var shrinkChecks = 0

    mutating func candidates<Input>(_ input: Input, shrink: (Input) -> [Input]) -> [Input] {
        visited.insert(String(reflecting: input))
        return shrink(input)
    }

    mutating func shouldCheck<Input>(_ candidate: Input) -> Bool {
        guard shrinkChecks < 200 else { return false }
        guard visited.insert(String(reflecting: candidate)).inserted else { return false }
        shrinkChecks += 1
        return true
    }

    func diagnostic<Input>(
        _ name: String, seed: UInt64, iteration: Int,
        original: Input, minimal: Input, reason: String
    ) -> String {
        let budget = shrinkChecks == 200 ? " (shrink limit reached)" : ""
        return """
            \(name) failed at iteration \(iteration) with seed 0x\(String(seed, radix: 16))
            Original input: \(String(reflecting: original))
            Minimal counterexample (\(shrinkChecks) shrink checks\(budget)): \(String(reflecting: minimal))
            Failure: \(reason)
            """
    }
}

private func propertyFailure(_ check: () throws -> Bool) -> String? {
    do { return try check() ? nil : "predicate returned false" } catch { return String(reflecting: error) }
}

func assertProperty<Input>(
    name: String = #function,
    iterations: Int = 250,
    seed: UInt64 = 0xDDCB_A008_2026_1206,
    generator: (inout PropertyRandom) -> Input,
    shrink: (Input) -> [Input],
    check: (Input) throws -> Bool,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    var random = PropertyRandom(seed: seed)
    for iteration in 1...iterations {
        let input = generator(&random)
        guard let failure = propertyFailure({ try check(input) }) else { continue }
        var reason = failure
        var minimal = input
        var cases = PropertyCases()
        var reduced = true
        while reduced && cases.shrinkChecks < 200 {
            reduced = false
            for candidate in cases.candidates(minimal, shrink: shrink) where cases.shouldCheck(candidate) {
                if let nextFailure = propertyFailure({ try check(candidate) }) {
                    (minimal, reason, reduced) = (candidate, nextFailure, true)
                    break
                }
            }
        }
        XCTFail(
            cases.diagnostic(name, seed: seed, iteration: iteration, original: input, minimal: minimal, reason: reason),
            file: file, line: line)
        return
    }
}

@MainActor
func assertAsyncProperty<Input: Sendable>(
    name: String = #function,
    iterations: Int = 250,
    parallelism: Int = 1,
    seed: UInt64 = 0xDDCB_A008_2026_1206,
    generator: (inout PropertyRandom) -> Input,
    shrink: (Input) -> [Input],
    check: @escaping @MainActor @Sendable (Input) async throws -> Bool,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    @MainActor @Sendable func failure(_ input: Input) async -> String? {
        do { return try await check(input) ? nil : "predicate returned false" } catch {
            return String(reflecting: error)
        }
    }

    var random = PropertyRandom(seed: seed)
    for first in stride(from: 1, through: iterations, by: parallelism) {
        let count = min(parallelism, iterations - first + 1)
        let batch = (0..<count).map { _ in generator(&random) }
        let failed: (Int, String)?
        if batch.count == 1 {
            failed = await failure(batch[0]).map { (0, $0) }
        } else {
            failed = await withTaskGroup(of: (Int, String?).self) { group in
                for (offset, input) in batch.enumerated() {
                    group.addTask { (offset, await failure(input)) }
                }
                var earliest: (Int, String)?
                for await (offset, reason) in group {
                    if let reason, offset < (earliest?.0 ?? count) {
                        earliest = (offset, reason)
                    }
                }
                return earliest
            }
        }
        guard let (offset, initialFailure) = failed else { continue }
        let input = batch[offset]
        var reason = initialFailure
        var minimal = input
        var cases = PropertyCases()
        var reduced = true
        while reduced && cases.shrinkChecks < 200 {
            reduced = false
            for candidate in cases.candidates(minimal, shrink: shrink) where cases.shouldCheck(candidate) {
                if let nextFailure = await failure(candidate) {
                    (minimal, reason, reduced) = (candidate, nextFailure, true)
                    break
                }
            }
        }
        XCTFail(
            cases.diagnostic(
                name, seed: seed, iteration: first + offset, original: input, minimal: minimal, reason: reason),
            file: file, line: line)
        return
    }
}

import DeckBarCore
import Foundation

struct Observations {
    var absoluteErrors: [Double] = []
    var relativeErrors: [Double] = []

    mutating func measure(_ observed: Double, truth: Double) {
        let error = abs(observed - truth)
        absoluteErrors.append(error)
        relativeErrors.append(error / truth)
    }

    func printSummary(_ name: String) {
        let squaredError = absoluteErrors.reduce(0) { $0 + $1 * $1 }
        print(name, absoluteErrors.count, absoluteErrors.max() ?? 0,
              sqrt(squaredError / Double(absoluteErrors.count)), (relativeErrors.max() ?? 0) * 1_000_000)
    }
}

print("metric samples max_absolute_error rmse max_relative_ppm")
var cpu = Observations()
for delta in [2, 5, 15, 44, 77] {
    let before = CPUCoreTicks(coreID: 0, cluster: .unknown, user: UInt64(UInt32.max) - 1,
                              system: 101, idle: 150, nice: 1)
    let after = CPUCoreTicks(coreID: 0, cluster: .unknown, user: UInt64(delta - 2),
                             system: 111, idle: 200, nice: 3)
    #if DECKBAR_BEFORE
    let measured = CPUUsageCalculator.calculate(previous: [before], current: [after])?.total ?? 0
    #else
    let measured = CPUUsageCalculator.calculate(previous: [before], current: [after], wrapping32BitCounters: true)?.total ?? 0
    #endif
    cpu.measure(measured, truth: Double(delta + 12) / Double(delta + 62))
}
cpu.printSummary("cpu_32bit_wrap_fraction")

var network = Observations()
var disk = Observations()
var diskBackward = Observations()
var diskJitter = Observations()
for interval in [700_000_000, 1_100_000_000, 1_200_000_000, 1_350_000_000, 1_500_000_000] {
    let delta = UInt64(interval)
    let before = UInt64(UInt32.max) - 1_000
    let elapsed = Double(interval) / 1_000_000_000
    func counters(_ received: UInt64) -> [NetworkInterfaceCounters] {
        [NetworkInterfaceCounters(name: "en0", isLoopback: false, isActive: true, bytesReceived: received, bytesSent: 0)]
    }
    #if DECKBAR_BEFORE
    let observedNetwork = NetworkRateCalculator.rates(
        previous: counters(before), current: counters(UInt64(UInt32(truncatingIfNeeded: before + delta))),
        elapsedSeconds: elapsed
    )?.downBytesPerSec ?? 0
    #else
    let observedNetwork = NetworkRateCalculator.rates(
        previous: counters(before), current: counters(before + delta), elapsedNanoseconds: delta
    )?.downBytesPerSec ?? 0
    #endif
    network.measure(Double(observedNetwork), truth: 1_000_000_000)

    let diskBefore = DiskIOCounters(bytesRead: 1024, bytesWritten: 1024)
    let diskAfter = DiskIOCounters(bytesRead: 1024 + delta, bytesWritten: 1024 + delta)
    #if DECKBAR_BEFORE
    let wallStart = Date(timeIntervalSinceReferenceDate: 786_000_000)
    let ordinaryWallEnd = wallStart.addingTimeInterval(elapsed)
    let correctedWallEnd = wallStart.addingTimeInterval(elapsed - 0.6)
    let backwardWallEnd = wallStart.addingTimeInterval(elapsed - 1.8)
    let shifted = DiskRateCalculator.rates(previous: diskBefore, current: diskAfter,
                                           elapsedSeconds: correctedWallEnd.timeIntervalSince(wallStart))
    let ordinary = DiskRateCalculator.rates(previous: diskBefore, current: diskAfter,
                                            elapsedSeconds: ordinaryWallEnd.timeIntervalSince(wallStart))
    let backward = DiskRateCalculator.rates(previous: diskBefore, current: diskAfter,
                                            elapsedSeconds: backwardWallEnd.timeIntervalSince(wallStart))
    #else
    let shifted = DiskRateCalculator.rates(previous: diskBefore, current: diskAfter, elapsedNanoseconds: delta)
    let ordinary = shifted
    let backward = shifted
    #endif
    disk.measure(Double(shifted?.readBytesPerSec ?? 0), truth: 1_000_000_000)
    diskJitter.measure(Double(ordinary?.readBytesPerSec ?? 0), truth: 1_000_000_000)
    diskBackward.measure(Double(backward?.readBytesPerSec ?? 0), truth: 1_000_000_000)
}
network.printSummary("network_32bit_wrap_Bps")
disk.printSummary("disk_wall_clock_adjustment_Bps")
diskJitter.printSummary("disk_timer_variation_Bps")
diskBackward.printSummary("disk_negative_wall_interval_Bps")

var mach = Observations()
let timebase = MachTimebase(numer: 125, denom: 3)
for seconds in [0.25, 0.5, 1, 1.25, 2, 64, 1_048_576, 536_870_912] {
    let ticks = UInt64(seconds * 24_000_000)
    mach.measure(timebase.seconds(fromTickDelta: ticks), truth: seconds)
}
mach.printSummary("mach_125_over_3_seconds")

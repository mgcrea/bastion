// Compiled into the staged RenderKitTable target only.
import Foundation
import RenderKitDiagnostics

@MainActor public enum BurstProfile {
  private static var start: UInt64?
  private static var totals: [String: Double] = [:]
  private static var attempts: [RenderFrame] = []
  private static var active = "other"

  private static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

  public static func begin() {
    totals = [:]
    attempts = []
    active = "other"
    start = now()
  }

  // Charge nested layout/draw work only to the innermost scope.
  @discardableResult public static func enter(_ next: String) -> String {
    let old = active
    if let previous = start {
      let t = now()
      totals[old, default: 0] += Double(t - previous) / 1e6
      start = t
    }
    active = next
    return old
  }

  static func frame() -> RenderFrame? {
    guard start != nil else { return nil }
    let frame = RenderFrame(id: attempts.count, tick: attempts.count)
    attempts.append(frame)
    return frame
  }

  public static func finish(submissions: Int) async {
    enter("done")
    start = nil
    for _ in 0..<20 {
      if attempts.allSatisfy({ $0.sample.settled }) { break }
      try? await Task.sleep(for: .milliseconds(10))
    }
    let samples = attempts.map(\.sample)
    let invalid = samples.filter { !$0.committed || !$0.completed || $0.failure != nil }
    guard samples.count == submissions && invalid.isEmpty else {
      print(
        "Invalid frames", invalid.map(\.id), "attempts", samples.count, "submissions", submissions)
      exit(6)
    }
    for name in totals.keys.sorted() { print("CPU main", name, totals[name]!) }
    print(
      "FRAMES", samples.count, "dropped", samples.filter { $0.dropped == true }.count,
      "pending", samples.filter { !$0.settled }.count)
    func report(_ name: String, _ path: KeyPath<RenderFrame.Sample, Double?>) {
      let times = samples.compactMap { $0[keyPath: path] }.sorted()
      guard !times.isEmpty else {
        print("TIME", name, 0, "NA", "NA")
        return
      }
      print(
        "TIME", name, times.count, times[(times.count - 1) / 2], times[(95 * times.count - 1) / 100]
      )
    }
    report("acquire", \.acquireMS)
    report("geometry", \.geometryMS)
    report("encode", \.encodeMS)
    report("schedule", \.scheduleMS)
    report("gpu", \.gpuMS)
    report("present", \.presentationMS)
  }
}

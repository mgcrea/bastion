import AppKit
import RenderKitTable
import SwiftUI

enum AuditLog { static let isEnabled = false }
struct AuditExport {
  static let unavailable = ""
  let note: String
  static func run() -> Self? { nil }
}

@main @MainActor struct Burst {
  static func main() {
    Task { @MainActor in
      do {
        try await run()
        exit(0)
      } catch {
        print(error)
        exit(1)
      }
    }
    NSApplication.shared.run()
  }
  static func run() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    let compact = ProcessInfo.processInfo.environment["BASTION_RENDER_LOG"] == "1"
    let store = LogStore.shared
    func append(_ i: Int) {
      store.appendCall(origin: "test/server", text: "read_record_\(i)", arguments: nil, id: UUID())
    }
    func mutate(_ i: Int) {
      for j in 0..<8 { append(2001 + 8 * i + j) }
      store.attachResult(store.entries[1988].id, nil, failed: i.isMultiple(of: 2))
    }
    for i in 0..<2000 { append(i) }
    if CommandLine.arguments.contains("--store") {
      // No table or view tree. Keep the prior array alive only in shared trials.
      let trials = [(false, false), (true, false), (false, true), (true, true)]
      for (shared, paced) in trials + trials.reversed() {
        var times = [Double]()
        for i in 0..<120 {
          if paced { try await Task.sleep(for: .milliseconds(33)) }
          let snapshot = shared ? store.entries : nil
          let start = CACurrentMediaTime()
          mutate(i)
          times.append((CACurrentMediaTime() - start) * 1000)
          withExtendedLifetime(snapshot) {}
        }
        precondition(store.entries.count == 2000 && store.entries.last?.text == "read_record_2960")
        times.sort()
        print("STORE shared=\(shared) paced=\(paced) medianMS=\(times[59]) p95MS=\(times[113])")
      }
      return
    }
    let host = NSHostingView(rootView: LogPane())
    let window = NSWindow(
      contentRect: NSRect(x: 60, y: 60, width: 980, height: 680),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    window.level = .floating
    window.orderFrontRegardless()
    try await Task.sleep(for: .seconds(1))
    func descendants(_ view: NSView) -> [NSView] {
      [view] + view.subviews.flatMap { descendants($0) }
    }
    let views = descendants(host)
    let table = views.compactMap { $0 as? RenderTableView }.first
    guard (table != nil) == compact else {
      print("Wrong renderer")
      exit(2)
    }
    let scroll =
      views.compactMap { $0 as? NSScrollView }.max {
        ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
      } ?? NSScrollView()
    append(2000)
    try await Task.sleep(for: .milliseconds(500))
    let startupFallbacks = table?.fallbacks ?? 0
    let submits = table?.submissions ?? 0
    var ticks = [Double]()
    var work = [Double]()
    let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    let start = CACurrentMediaTime()
    let batches = 120
    var missed = [Int]()
    for i in 0..<batches {
      guard window.occlusionState.contains(.visible) else {
        print("Occluded at batch", i)
        exit(3)
      }
      let before = table?.submissions
      let t = CACurrentMediaTime()
      mutate(i)
      work.append((CACurrentMediaTime() - t) * 1000)
      try await Task.sleep(for: .milliseconds(33))
      ticks.append((CACurrentMediaTime() - t) * 1000)
      if compact && table?.submissions == before { missed.append(i) }
    }
    try await Task.sleep(for: .milliseconds(500))
    let ms = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e6
    guard let document = scroll.documentView else {
      print("No document")
      exit(4)
    }
    let gap = document.bounds.height - scroll.contentView.bounds.maxY
    let frames = (table?.submissions ?? 0) - submits
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let p95 = (95 * batches - 1) / 100
    if !missed.isEmpty { print("No submission within batch", missed) }
    precondition(store.entries.count == 2000 && store.entries.last?.text == "read_record_2960")
    guard document.bounds.height > 20000, gap < 3,
      !compact || (missed.isEmpty && frames >= batches && table?.fallbacks == startupFallbacks)
    else {
      print(
        "Invalid burst", compact, "gap", gap, "submissions", frames, "fallbacks",
        (table?.fallbacks ?? 0) - startupFallbacks)
      exit(5)
    }
    print(
      "BURST compact=\(compact) cpuMS=\(Int(ms)) elapsed=\(CACurrentMediaTime()-start) mutationP95=\(work.sorted()[p95]) intervalP95=\(ticks.sorted()[p95]) gap=\(gap) frames=\(frames) startupFallbacks=\(startupFallbacks) fallback=\((table?.fallbacks ?? 0) - startupFallbacks) peakMiB=\(usage.ru_maxrss/1_048_576)"
    )
  }
}

import AppKit
import RenderKitTable
import SwiftUI

@main @MainActor struct DirectCheck {
  static func main() async throws {
    _ = NSApplication.shared
    let store = LogStore.shared
    let table = RenderTableView(rowCount: 0, columns: [], rowHeight: 26) { _, _ in "" }
    table.frame = NSRect(x: 0, y: 0, width: 980, height: 600)
    let state = CompactLog.Coordinator()
    var selection: UUID?
    var status = LogPane.Availability()
    func configure(_ calls: Bool, follow: Bool = true, revision: Int = 0) {
      state.host = table
      state.configuration = CompactLog(
        entries: [], following: follow, formatRevision: revision,
        selection: Binding(get: { selection }, set: { selection = $0 }), callsOnly: calls,
        availability: Binding(get: { status }, set: { status = $0 }))
      state.schedule()
    }
    func waitFor(_ predicate: () -> Bool) async throws {
      for _ in 0..<100 {
        try await Task.sleep(for: .milliseconds(5))
        if predicate() { return }
      }
      fatalError("Direct view failed to converge")
    }
    configure(true)
    store.append(origin: "test", level: .info, "hidden")
    try await waitFor { !status.empty && status.filteredEmpty }
    let id = UUID()
    store.appendCall(origin: "test", text: "call", arguments: nil, id: id)
    try await waitFor { state.ids == [id] && !status.filteredEmpty }
    table.onSelection?(0)
    precondition(selection == id)
    store.attachResult(id, "error", failed: true)
    configure(false, follow: false, revision: 1)
    try await waitFor {
      state.failures == [false, true] && table.selectedRow == 1 && !state.following
        && state.formatRevision == 1
    }
    store.clear()
    try await waitFor {
      state.ids.isEmpty && status.empty && selection == nil && table.selectedRow == nil
    }
    store.append(origin: "test", level: .info, "queued")
    CompactLog.dismantleNSView(table, coordinator: state)
    try await Task.sleep(for: .milliseconds(30))
    precondition(state.ids.isEmpty && table.onSelection == nil && state.configuration == nil)
    print("Direct log checks passed")
  }
}

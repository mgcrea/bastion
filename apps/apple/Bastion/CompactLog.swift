import AppKit
import RenderKitTable
import SwiftUI

/// The log ring can evict several entries at once, even at constant row count.
struct CompactLog: NSViewRepresentable {
  let entries: [LogStore.Entry]
  let following: Bool
  var formatRevision = 0
  @Binding var selection: UUID?
  let callsOnly: Bool
  let availability: Binding<LogPane.Availability>?
  private static let height: CGFloat = 26
  private static let columns = [
    RenderColumn("Time", width: 100), RenderColumn("Status", width: 78),
    RenderColumn("Origin", width: 155), RenderColumn("Message", width: 640),
  ]

  @MainActor final class Coordinator {
    weak var host: RenderTableView?
    var configuration: CompactLog?
    private var scheduled = false
    private var observing = false

    // Observation fires before writes. Read once after the synchronous batch
    // and use the latest controls, even if a filter changed in the meantime.
    func schedule() {
      guard !scheduled else { return }
      scheduled = true
      Task { @MainActor [weak self] in self?.refresh() }
    }

    private func refresh() {
      scheduled = false
      guard let host, let configuration, let availability = configuration.availability else {
        return
      }
      let all: LogStore.Ring
      if observing {
        all = LogStore.shared.entries
      } else {
        observing = true
        all = withObservationTracking {
          LogStore.shared.entries
        } onChange: { [weak self] in
          Task { @MainActor in
            guard let self else { return }
            self.observing = false
            self.schedule()
          }
        }
      }
      let rows = configuration.callsOnly ? all.filter { $0.level == .call } : Array(all)
      let status = LogPane.Availability(empty: all.isEmpty, filteredEmpty: rows.isEmpty)
      if availability.wrappedValue != status { availability.wrappedValue = status }
      if let selected = configuration.selection, !all.contains(where: { $0.id == selected }) {
        configuration.selection = nil
      }
      configuration.apply(host, self, rows)
    }

    var ids: [UUID] = []
    var failures: [Bool] = []
    var following = false
    var formatRevision = 0
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> RenderTableView {
    RenderTableView(rowCount: 0, columns: Self.columns, rowHeight: Self.height) { _, _ in "" }
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: RenderTableView, context: Context)
    -> CGSize?
  {
    proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ table: RenderTableView, context: Context) {
    let state = context.coordinator
    if availability != nil {
      state.host = table
      state.configuration = self
      state.schedule()
    } else {
      apply(table, state, entries)
    }
  }

  static func dismantleNSView(_ table: RenderTableView, coordinator: Coordinator) {
    coordinator.host = nil
    coordinator.configuration = nil
    table.onSelection = nil
  }

  private func apply(_ table: RenderTableView, _ state: Coordinator, _ entries: [LogStore.Entry]) {
    let scroll = table.scroll
    let clip = scroll.contentView
    let old = clip.bounds.origin
    let ids = entries.map(\.id)
    let follow = LogAnchor.shouldFollow(
      enabled: following, wasEnabled: state.following,
      previous: state.ids.last, next: ids.last)
    state.following = following
    // Entry fields displayed here are immutable except for the failure flag.
    let failures = entries.map(\.failed)
    let selected = selection.flatMap { ids.firstIndex(of: $0) }
    let formatChanged = state.formatRevision != formatRevision
    state.formatRevision = formatRevision
    if !formatChanged && state.ids == ids && state.failures == failures {
      table.select(selected)
      if follow { scrollToEnd(scroll) }
      return
    }
    let top = LogAnchor.offset(
      previous: state.ids, next: ids,
      y: old.y, height: Self.height)
    let oldIDs = state.ids
    let oldFailures = state.failures
    state.ids = ids
    state.failures = failures
    table.onSelection = { [binding = $selection] index in
      binding.wrappedValue = index.map { ids[$0] }
    }
    // Keep payloads out of the table's escaping cell provider.
    let rows = entries.map { ($0.at, $0.failed, $0.level.rawValue, $0.origin, $0.text) }
    let provider: (Int, Int) -> String = { row, column in
      let (at, failed, level, origin, text) = rows[row]
      switch column {
      case 0: return at.formatted(.dateTime.hour().minute().second())
      case 1: return failed ? "Failed" : level
      case 2: return origin
      default:
        return String(text.prefix(256)).replacingOccurrences(of: "\n", with: " ")
      }
    }
    if formatChanged || oldIDs.count != ids.count {
      table.reload(rowCount: entries.count, columns: Self.columns, text: provider)
    } else {
      let shift = ids.first.flatMap { oldIDs.firstIndex(of: $0) } ?? oldIDs.count
      table.shiftRows(
        by: shift,
        keep: { old, new in
          oldIDs[old] == ids[new] && oldFailures[old] == failures[new]
        }, text: provider)
    }
    table.select(selected)
    table.layoutSubtreeIfNeeded()
    let bottom = max(0, CGFloat(ids.count) * Self.height - clip.bounds.height)
    clip.scroll(to: NSPoint(x: old.x, y: follow ? bottom : min(top, bottom)))
    scroll.reflectScrolledClipView(clip)
  }

  private func scrollToEnd(_ scroll: NSScrollView) {
    let clip = scroll.contentView
    let bottom = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: bottom))
    scroll.reflectScrolledClipView(clip)
  }
}

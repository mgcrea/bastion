// Fixed full-ring comparison only. Both arms use the staged CompactLog adapter.
import AppKit
import RenderKitTable

@MainActor protocol BurstTable: NSView {
  var submissions: Int { get }
  var fallbacks: Int { get }
  var tailMessage: String { get }
  var replyStatus: String { get }
  var survivorStatus: String { get }
  var scroll: NSScrollView { get }
}
extension RenderTableView: BurstTable {}

private final class LogField: NSTextField {
  var drawn: ((String) -> Void)?
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    drawn?(stringValue)
  }
}

final class NativeTable: NSView, BurstTable, NSTableViewDataSource, NSTableViewDelegate {
  let scroll = NSScrollView()
  private let grid = NSTableView()
  private var count = 0
  private var provider: (Int, Int) -> String
  private(set) var submissions = 0
  private var drawnTail = ""
  let fallbacks = 0
  var onSelection: ((Int?) -> Void)?

  init(
    rowCount: Int, columns: [RenderColumn], rowHeight: CGFloat,
    text: @escaping (Int, Int) -> String
  ) {
    provider = text
    super.init(frame: .zero)
    grid.style = .plain
    grid.intercellSpacing = .zero
    grid.usesAutomaticRowHeights = false
    grid.rowHeight = rowHeight
    grid.columnAutoresizingStyle = .noColumnAutoresizing
    for (i, spec) in columns.enumerated() {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(i)))
      column.title = spec.title
      column.width = spec.width
      column.resizingMask = []
      grid.addTableColumn(column)
    }
    grid.delegate = self
    grid.dataSource = self
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.documentView = grid
    addSubview(scroll)
  }
  required init?(coder: NSCoder) { nil }
  override func layout() {
    super.layout()
    scroll.frame = bounds
  }
  func numberOfRows(in tableView: NSTableView) -> Int { count }

  func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    guard let id = column?.identifier, let index = Int(id.rawValue) else { return nil }
    let label =
      grid.makeView(withIdentifier: id, owner: nil) as? LogField
      ?? LogField(frame: .zero)
    label.identifier = id
    label.isEditable = false
    label.isBordered = false
    label.drawsBackground = false
    label.drawn = nil
    if row == 1999 && index == 3 {
      label.drawn = { [weak self] value in
        guard let self, self.drawnTail != value else { return }
        self.drawnTail = value
        self.submissions += 1
      }
    }
    label.font = .systemFont(ofSize: 13)
    label.maximumNumberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.stringValue = provider(row, index)
    return label
  }
  func reload(rowCount: Int, columns: [RenderColumn], text: @escaping (Int, Int) -> String) {
    provider = text
    count = rowCount
    grid.reloadData()
  }
  func shiftRows(by shift: Int, keep: (Int, Int) -> Bool, text: @escaping (Int, Int) -> String) {
    provider = text
    let visible = grid.rows(in: grid.preparedContentRect.union(grid.visibleRect))
    for row in visible.location..<NSMaxRange(visible) {
      // Ascending order leaves each source row untouched until copied.
      let old = row + shift
      let reuse = old < count && keep(old, row)
      for col in 0..<grid.numberOfColumns {
        guard let label = field(row, col) else { continue }
        let prior = reuse ? field(old, col)?.stringValue : nil
        let value = prior ?? text(row, col)
        if label.stringValue != value { label.stringValue = value }
      }
    }
  }
  func select(_ row: Int?) {
    if let row { grid.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
  }
  private func field(_ row: Int, _ col: Int) -> NSTextField? {
    grid.view(atColumn: col, row: row, makeIfNecessary: false) as? NSTextField
  }
  var tailMessage: String { drawnTail }
  var replyStatus: String { field(1988, 1)?.stringValue ?? "" }
  var survivorStatus: String { field(1980, 1)?.stringValue ?? "" }
}

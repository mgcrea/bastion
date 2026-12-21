"""Instrument only the temporary SwiftPM copy made by bench-log.sh."""
from pathlib import Path
import shutil
import sys

root = Path(sys.argv[1])
kit = root / 'swift-render-kit'
table = kit / 'Sources/RenderKitTable'
app = root / 'Sources'


def replace(path, marker, replacement):
    text = path.read_text()
    if text.count(marker) != 1:
        raise SystemExit(f'Expected exactly one {marker!r} in {path}')
    path.write_text(text.replace(marker, replacement))


def scope(path, marker, name):
    replace(path, marker, marker + f'''
      let parent = BurstProfile.enter("{name}")
      defer {{ BurstProfile.enter(parent) }}''')


shutil.copy(Path(__file__).with_name('log-profile.swift'), table)
dep = '.target(name: "RenderKitTable", dependencies: ['
replace(kit / 'Package.swift', dep, dep + '"RenderKitDiagnostics", ')
view = table / 'RenderTable.swift'
scope(view, 'override func draw(_ dirtyRect: NSRect) {', 'draw')
scope(view, 'text: @escaping (Int, Int) -> String) {\n      precondition((0...geometry.rowCount).contains(shift))', 'shift')
scope(view, '@objc private func refresh() {', 'refresh')
scope(view, 'private func label(_ value: String, width: CGFloat) -> TextLayout {', 'layout')
replace(view, '      geometry = TableViewport(\n        rowCount: rowCount, rowHeight: geometry.rowHeight',
        '''      let parent = BurstProfile.enter("reload")
      defer { BurstProfile.enter(parent) }
      geometry = TableViewport(
        rowCount: rowCount, rowHeight: geometry.rowHeight''')
replace(view, 'let drawable = metal.nextDrawable(), renderer.present(scene, on: drawable, scale: scale)',
        'profiledPresent(renderer, scale: scale)')
replace(view, '    override func draw(', '''    private func profiledPresent(_ renderer: GlyphRenderer, scale: CGFloat) -> Bool {
      let frame = BurstProfile.frame()
      guard let drawable = metal.nextDrawable() else { return false }
      frame?.acquired()
      return renderer.present(scene, on: drawable, scale: scale, frame: frame)
    }

    override func draw(''')
pane = app / 'Pane.swift'
replace(pane, 'import SwiftUI', 'import SwiftUI\nimport RenderKitTable')
replace(pane, 'let shown = direct ? [] : entries', 'let shown = direct ? [] : profiledEntries()')
replace(pane, 'struct LogPane: View {', '''struct LogPane: View {
  private func profiledEntries() -> [LogStore.Entry] {
    let parent = BurstProfile.enter("snapshot")
    defer { BurstProfile.enter(parent) }
    return entries
  }''')
scope(app / 'CompactLog.swift', 'func updateNSView(_ table: RenderTableView, context: Context) {', 'adapter')
burst = app / 'log-burst.swift'
replace(burst, 'let batches = 120', 'BurstProfile.begin()\n    let batches = 120')
replace(burst, '      mutate(i)\n      work.append', '''      let parent = BurstProfile.enter("mutation")
      mutate(i)
      BurstProfile.enter(parent)
      work.append''')
replace(burst, '    guard let document = scroll.documentView',
        '''    let elapsed = CACurrentMediaTime() - start
    await BurstProfile.finish(submissions: (table?.submissions ?? 0) - submits)
    guard let document = scroll.documentView''')
replace(burst, 'CACurrentMediaTime()-start', 'elapsed')
(root / 'profile').touch()

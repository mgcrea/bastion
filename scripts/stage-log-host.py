"""Fixed full-ring, unfiltered Follow benchmark. Patch temporary sources only."""
from pathlib import Path
import sys

root = Path(sys.argv[1])
app = root / 'Sources'
table = root / 'swift-render-kit/Sources/RenderKitTable/RenderTable.swift'
pane = app / 'Pane.swift'
compact = app / 'CompactLog.swift'
burst = app / 'log-burst.swift'


def swap(path, marker, replacement):
    text = path.read_text()
    if text.count(marker) != 1:
        raise SystemExit(f'Expected exactly one {marker!r} in {path}')
    path.write_text(text.replace(marker, replacement))


# Exercise the real direct coordinator and controls in both direct arms.
swap(pane, 'private static let useDirect = setting == "direct"',
     'private static let useDirect = ["direct", "native"].contains(CompactLog.mode)')
swap(compact, 'struct CompactLog: NSViewRepresentable {',
     'struct CompactLog: NSViewRepresentable {\n  static let mode = ProcessInfo.processInfo.environment["HOST_MODE"]!')
swap(compact, 'if formatChanged || oldIDs.count != ids.count',
     'if Self.mode == "baseline" || formatChanged || oldIDs.count != ids.count')

swap(table, '    public func select(_ row: Int?) {', '''    public private(set) var tailMessage = ""
    public private(set) var replyStatus = ""
    public private(set) var survivorStatus = ""

    public func select(_ row: Int?) {''')
swap(table, '      surface.frame = rect', '''      tailMessage = cells[Key(row: 1999, column: 3)]?.attributedString.string ?? ""
      replyStatus = cells[Key(row: 1988, column: 1)]?.attributedString.string ?? ""
      survivorStatus = cells[Key(row: 1980, column: 1)]?.attributedString.string ?? ""
      surface.frame = rect''')
swap(burst, '      if compact && table?.submissions == before { missed.append(i) }', '''      if compact && table?.submissions == before { missed.append(i); continue }
      guard let live = table, live.window === window,
            live.survivorStatus == (store.entries[1980].failed ? "Failed" : store.entries[1980].level.rawValue),
            live.tailMessage == store.entries[1999].text,
            live.replyStatus == (store.entries[1988].failed ? "Failed" : store.entries[1988].level.rawValue)
      else { print("Stale host or content", i); exit(7) }
''')
swap(burst, '"BURST compact=', '"BURST host=\\(CompactLog.mode) compact=')
(root / 'host-trial').touch()

if '--native' in sys.argv:
    import shutil
    shutil.copy(Path(__file__).with_name('log-native.swift'), app)
    call = 'CompactLog(' + pane.read_text().split('CompactLog(', 1)[1].split('.onReceive', 1)[0].rstrip()
    assert call.startswith('CompactLog(') and ''.join(call.split()).endswith('nil)')
    swap(pane, call, 'Group { if CompactLog.mode == "native" { ' +
         call.replace('CompactLog', 'NativeLog') + ' } else { ' + call + ' } }')
    native = compact.read_text().replace('CompactLog', 'NativeLog').replace(
        'RenderTableView', 'NativeTable')
    (app / 'NativeLog.swift').write_text(native)
    swap(burst, 'as? RenderTableView', 'as? any BurstTable')
    start = burst.read_text().index('    let scroll =')
    end = burst.read_text().index('    append(2000)', start)
    swap(burst, burst.read_text()[start:end], '''    guard let scroll = table?.scroll,
      (table is NativeTable) == (CompactLog.mode == "native") else { exit(8) }
''')
    swap(burst, 'gap < 3', 'abs(gap) < 3')
    swap(burst, ' frames=',' updates=')
    (root / 'native-trial').touch()

import Foundation

// Compile with the LogStore portion of Log.swift, as in bench-log.sh.
@main @MainActor struct LogRingCheck {
  static func main() {
    let store = LogStore.shared
    func add(_ text: String) { store.append(origin: "test", level: .info, text) }
    for i in 0..<2000 { add(String(i)) }
    let snapshot = store.entries
    LogStore.onCall = { entry in
      precondition(store.entries.count == 2001 && store.entries.last?.id == entry.id)
    }
    for i in 2000..<6500 { add(String(i)) }
    LogStore.onCall = nil
    precondition(store.entries.map(\.text) == (4500..<6500).map(String.init))
    precondition(snapshot.map(\.text) == (0..<2000).map(String.init))
    let wrapped = store.entries
    store.attachResult(wrapped[1988].id, "failed", failed: true)
    precondition(store.entries[1988].failed && !wrapped[1988].failed)
    var notified = false
    LogStore.onResult = { id, _, _ in notified = id == snapshot[0].id }
    store.attachResult(snapshot[0].id, "late", failed: true)
    precondition(notified && store.entries.filter(\.failed).count == 1)
    LogStore.onResult = nil
    add(String(repeating: "x", count: 4 * 1024 * 1024 + 1))
    precondition(store.entries.count == 1)
    add("after")
    precondition(store.entries.map(\.text) == ["after"])
    store.clear()
    precondition(store.entries.isEmpty)
    let chunk = String(repeating: "x", count: 1024 * 1024)
    for _ in 0..<7 { add(chunk) }
    precondition(store.entries.count == 4)
    add("small")
    for i in 0..<20 { add(String(i)) }
    precondition(store.entries.suffix(20).map(\.text) == (0..<20).map(String.init))
    store.clear()
    add("reset")
    precondition(store.entries.map(\.text) == ["reset"])
  }
}

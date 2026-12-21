import Foundation

@main
struct LogAnchorCheck {
  static func main() {
    let old = (0..<2000).map { _ in UUID() }
    let y: CGFloat = 26 * 800 + 5.5
    for trim in [0, 1, 200, 800, 801, 2000] {
      let next = Array(old.dropFirst(trim)) + (0..<trim).map { _ in UUID() }
      let offset = LogAnchor.offset(previous: old, next: next, y: y, height: 26)
      precondition(offset == (trim <= 800 ? y - CGFloat(trim * 26) : 0))
      for enabled in [false, true] {
        for wasEnabled in [false, true] {
          let follow = LogAnchor.shouldFollow(
            enabled: enabled, wasEnabled: wasEnabled,
            previous: old.last, next: next.last)
          precondition(follow == (enabled && (!wasEnabled || trim > 0)))
        }
      }
    }
    precondition(LogAnchor.offset(previous: old, next: [], y: y, height: 26) == 0)
    print("Log anchor and Follow checks passed")
  }
}

import Foundation

enum LogAnchor {
  static func shouldFollow(enabled: Bool, wasEnabled: Bool, previous: UUID?, next: UUID?) -> Bool {
    enabled && (!wasEnabled || previous != next)
  }

  // Removal is always from the head, so the first survivor of an evicted
  // anchor is at zero. Preserve the fractional inset for surviving entries.
  static func offset(previous: [UUID], next: [UUID], y: CGFloat, height: CGFloat) -> CGFloat {
    let position = max(0, y)
    let row = Int(position / height)
    guard previous.indices.contains(row), let index = next.firstIndex(of: previous[row]) else {
      return 0
    }
    return max(0, position + CGFloat(index - row) * height)
  }
}

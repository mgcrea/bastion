import Foundation

/// What to do when a loopback server that an app on this Mac serves refuses the connection: open
/// the app, wait for an opening already under way, wait out a recent failure, or say the app is
/// open and not answering.
///
/// Keyed by bundle id, never by profile or server. Two profiles of one server, or two servers one
/// app serves, are one app to open, and a ledger per `RemoteInstance` (one per profile) would open
/// it once for each of them. `AppLauncher` holds the one ledger, behind a lock.
///
/// Its own file, Foundation only, so `scripts/unit-check.swift` compiles it.
nonisolated struct AppLaunchLedger: Sendable {
  /// How long an app is given, from the moment it is opened, before its server has to answer.
  /// Short of a client's own connect timeout, which is the budget this spends: Claude Code gives a
  /// server 30 s by default.
  static let readyWindow: TimeInterval = 20
  /// How long after an app failed to open, or opened and never answered, before Bastion opens it
  /// again. Without it, every request from every client relaunches an app that cannot serve.
  static let cooldown: TimeInterval = 60

  enum Decision: Equatable, Sendable {
    /// Nobody is opening it: open it now, and wait for its server until then.
    case launch(until: Date)
    /// It is already being opened, by Bastion or by the person moments ago: wait until then.
    case wait(until: Date)
    /// It failed recently. Not opened again until then.
    case coolingDown(until: Date)
    /// It has been running a while and its server does not answer, which opening it again
    /// cannot fix: its MCP server is off, or on another port.
    case notAnswering
  }

  private struct Entry: Sendable {
    var waitingUntil: Date?
    var failedAt: Date?
  }

  private var entries: [String: Entry] = [:]

  /// Decides for `bundleID`, and records a launch when that is the answer, in one step: the caller
  /// holds the lock across this, so the second of two concurrent requests finds the first one's
  /// launch and waits for it rather than opening the app a second time.
  ///
  /// `running` and `launchedAt` describe the app as `NSRunningApplication` saw it just before.
  mutating func decide(bundleID: String, now: Date, running: Bool, launchedAt: Date?) -> Decision {
    let entry = entries[bundleID] ?? Entry()
    if let until = entry.waitingUntil, Self.pending(until, span: Self.readyWindow, now: now) {
      return .wait(until: until)
    }
    if let failed = entry.failedAt,
      Self.pending(failed.addingTimeInterval(Self.cooldown), span: Self.cooldown, now: now)
    {
      return .coolingDown(until: failed.addingTimeInterval(Self.cooldown))
    }
    if running {
      // Opened moments ago by somebody else, the person or a login item: still starting.
      if let launchedAt,
        Self.pending(
          launchedAt.addingTimeInterval(Self.readyWindow), span: Self.readyWindow, now: now)
      {
        return .wait(until: launchedAt.addingTimeInterval(Self.readyWindow))
      }
      return .notAnswering
    }
    let until = now.addingTimeInterval(Self.readyWindow)
    entries[bundleID] = Entry(waitingUntil: until, failedAt: nil)
    return .launch(until: until)
  }

  /// Whether `end`, set at most `span` before it, is still ahead. These are wall-clock times,
  /// so an end further off than `span` means the clock went back since it was set: taken as
  /// over, rather than holding a request in a 250 ms retry loop, or the app closed, for as long
  /// as the clock moved.
  private static func pending(_ end: Date, span: TimeInterval, now: Date) -> Bool {
    end > now && end <= now.addingTimeInterval(span)
  }

  /// Its server answered, or the launch was given up for a reason a retry would not change (the
  /// app is not installed). Forgets everything about it.
  mutating func clear(bundleID: String) {
    entries[bundleID] = nil
  }

  /// It did not open, or opened and its server did not answer in time.
  mutating func failed(bundleID: String, now: Date) {
    entries[bundleID] = Entry(waitingUntil: nil, failedAt: now)
  }
}

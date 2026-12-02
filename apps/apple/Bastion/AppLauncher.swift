import AppKit
import os

/// Which app serves each loopback server, for the ones the person asked Bastion to open when a
/// client needs it. Server id → bundle id.
///
/// Kept on this Mac only, in its defaults, and never part of the server's definition, which
/// iCloud syncs. A definition that named an app would open it on every Mac it reached, past the
/// approval a custom server waits for there (`ServerApprovals` compares what a server runs or
/// reaches, and an app to open is neither). Here, each Mac opens what somebody at it chose. It
/// also survives a repeat `bastion://add-server` handoff, which replaces the definition.
///
/// Defaults rather than the Keychain, unlike the approvals: a process able to write this could
/// open the same app itself, so forging it gains nothing.
nonisolated enum AppLaunchSettings {
  static let defaultsKey = "openAppOnConnect"
  /// For the caption that promises it.
  static var readyWindow: TimeInterval { AppLaunchLedger.readyWindow }

  private static var all: [String: String] {
    UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
  }

  /// The app to open for `serverID`, read from any thread.
  static func bundleID(for serverID: String) -> String? { all[serverID] }

  static func set(_ bundleID: String?, for serverID: String) {
    var updated = all
    // What another app said about itself, or this one under a name the server has given up,
    // describes nothing this server now serves.
    if updated[serverID] != bundleID { AppCatalogCopies.forget(serverID: serverID) }
    updated[serverID] = bundleID
    if updated.isEmpty {
      UserDefaults.standard.removeObject(forKey: defaultsKey)
    } else {
      UserDefaults.standard.set(updated, forKey: defaultsKey)
    }
  }

  /// Whether `endpoint` is one an app on this Mac can serve, so the option is worth showing.
  static func applies(to endpoint: URL) -> Bool {
    RemoteEndpoint.isLoopbackLiteral(endpoint.host() ?? "")
  }

  /// The app's own name for itself, or nil when it is not installed here.
  static func appName(bundleID: String) -> String? {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
      return nil
    }
    // With "Show all filename extensions" on, the display name keeps the extension.
    let display = FileManager.default.displayName(atPath: url.path)
    return display.hasSuffix(".app") ? String(display.dropLast(4)) : display
  }
}

/// The saved `AppCatalogCopy` of each profile whose server has an app to open, in
/// `app-catalogs.json`. A cache, kept on this Mac only and never synced, like the choice of app
/// it serves: a file that cannot be read is started again from empty, since everything in it is
/// learned again the next time each app answers.
///
/// Keyed by profile (`<profile>/<server>`), since what a server lists can depend on whose
/// credential asked.
nonisolated enum AppCatalogCopies {
  private static var fileURL: URL {
    AppSupport.directory.appendingPathComponent("app-catalogs.json")
  }
  /// Read from disk once, then kept here and written through.
  private static let copies = OSAllocatedUnfairLock<[String: AppCatalogCopy]?>(initialState: nil)

  /// The copy saved for `key`, current or not: `isCurrent` says, and costs a read of the app's
  /// `Info.plist`, so it is asked only once the app is found closed.
  static func saved(for key: String) -> AppCatalogCopy? {
    copies.withLock { loaded(&$0)[key] }
  }

  /// Whether `copy` still describes the app chosen for its server, at `endpoint`, at the
  /// version now installed. False when the app is gone.
  static func isCurrent(_ copy: AppCatalogCopy, bundleID: String, endpoint: URL) -> Bool {
    stamp(bundleID: bundleID, endpoint: endpoint) == copy.stamp
  }

  static func save(_ copy: AppCatalogCopy, for key: String) {
    copies.withLock {
      var all = loaded(&$0)
      all[key] = copy
      $0 = all
      write(all)
    }
  }

  /// One list of `key`'s copy, as the app answered it live. Written only when it changed:
  /// clients re-list every minute, and nearly always get the same answer.
  static func update(key: String, method: String, result: [String: Any]) {
    let frozen = SendableJSON(result)
    copies.withLock {
      var all = loaded(&$0)
      guard let copy = all[key], let updated = copy.replacing(method, with: frozen.value) else {
        return
      }
      all[key] = updated
      $0 = all
      write(all)
    }
  }

  /// Every profile's copy for `serverID`.
  static func forget(serverID: String) {
    copies.withLock {
      var all = loaded(&$0)
      let before = all.count
      all = all.filter { $0.value.serverID != serverID }
      $0 = all
      if all.count != before { write(all) }
    }
  }

  /// What `bundleID` is now: where it is installed decides which `Info.plist` is read. Nil when
  /// it is not installed, which no copy answers for.
  static func stamp(bundleID: String, endpoint: URL) -> AppCatalogCopy.Stamp? {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
      let versions = AppCatalogCopy.versions(ofAppAt: url)
    else { return nil }
    return AppCatalogCopy.Stamp(
      bundleID: bundleID, endpoint: endpoint.absoluteString, version: versions.version,
      build: versions.build)
  }

  private static func loaded(_ cached: inout [String: AppCatalogCopy]?) -> [String: AppCatalogCopy]
  {
    if let cached { return cached }
    var read: [String: AppCatalogCopy] = [:]
    if let data = try? Data(contentsOf: fileURL),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
    {
      for (key, entry) in object {
        // A server whose app is no longer chosen, or a profile since removed, leaves its copy
        // behind; the first is dropped here, the second costs a few kilobytes.
        guard let copy = AppCatalogCopy(json: entry),
          AppLaunchSettings.bundleID(for: copy.serverID) != nil
        else { continue }
        read[key] = copy
      }
    }
    cached = read
    return read
  }

  /// Encoded and written on `writer`, never under the lock a request thread waits on to read a
  /// copy. Queued while still holding it, so the writes land in the order the changes were made.
  private static let writer = DispatchQueue(label: "io.mgcrea.bastion.app-catalogs")

  private static func write(_ all: [String: AppCatalogCopy]) {
    writer.async {
      let object = all.mapValues(\.json)
      guard JSONSerialization.isValidJSONObject(object),
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
      else { return }
      AppSupport.ensureDirectory()
      do {
        try data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes(
          [.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
      } catch {
        hostLog(
          "servers", .error, "could not save app-catalogs.json: \(error.localizedDescription)")
      }
    }
  }
}

/// Opens the app behind a loopback server when a client needs it and it is not running.
///
/// Called from `RemoteInstance` on the connection's own thread, which then polls the endpoint
/// until the deadline `bringUp` returns, as every upstream request there blocks. The open itself
/// is not waited for: `NSWorkspace` reports it when the app has finished launching, which can be
/// later than its server answers, so the endpoint answering is the readiness that counts, and an
/// open that fails is reported through `check` to whoever is waiting. `AppLaunchLedger` decides
/// when to open; this does what it decides, and turns each way of failing into the sentence the
/// client is shown.
nonisolated enum AppLauncher {
  private static let ledger = OSAllocatedUnfairLock(initialState: AppLaunchLedger())
  /// Why the last open of each app failed, until the next one or until its server answers.
  private static let openFailures = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

  /// Makes sure `bundleID` is running, or being opened, and returns when to stop waiting for its
  /// server. Throws the sentence for the client when there is nothing worth waiting for.
  static func bringUp(
    bundleID: String, server: BastionServer, endpoint: URL, origin: String
  ) throws -> Date {
    let name = AppLaunchSettings.appName(bundleID: bundleID) ?? server.displayName
    let live = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
      .first { !$0.isTerminated }
    let now = Date()
    let decision = ledger.withLock {
      $0.decide(bundleID: bundleID, now: now, running: live != nil, launchedAt: live?.launchDate)
    }
    // A failed open is the reason for a cooldown, and nothing else's. Past it, the app may have
    // been mended and opened by hand, and an old failure would cut short the wait for it.
    if case .coolingDown = decision {} else { openFailures.withLock { $0[bundleID] = nil } }

    switch decision {
    case .wait(let until):
      return until
    case .notAnswering:
      throw Supervisor.SupervisorError.appUnavailable(
        "\(name) is open, and nothing answers at \(endpoint.absoluteString). Check that its MCP "
          + "server is switched on in its settings.")
    case .coolingDown(let until):
      if let message = openFailures.withLock({ $0[bundleID] }) {
        throw Supervisor.SupervisorError.appUnavailable(message)
      }
      let seconds = max(1, Int(until.timeIntervalSinceNow.rounded(.up)))
      throw Supervisor.SupervisorError.appUnavailable(
        "\(name) was opened less than a minute ago and nothing answered at "
          + "\(endpoint.absoluteString), so Bastion does not open it again for another "
          + "\(seconds)s. "
          + "Check that its MCP server is switched on in its settings.")
    case .launch(let until):
      try open(bundleID: bundleID, name: name, server: server, origin: origin)
      return until
    }
  }

  /// Throws when the open under way has failed, so a request waiting on it stops now rather
  /// than at the deadline.
  static func check(bundleID: String) throws {
    if let message = openFailures.withLock({ $0[bundleID] }) {
      throw Supervisor.SupervisorError.appUnavailable(message)
    }
  }

  /// Its server answered: the next refusal is a new story.
  static func answered(bundleID: String) {
    ledger.withLock { $0.clear(bundleID: bundleID) }
    openFailures.withLock { $0[bundleID] = nil }
  }

  /// Its server did not answer before the deadline `bringUp` gave.
  static func gaveUp(bundleID: String) {
    ledger.withLock { $0.failed(bundleID: bundleID, now: Date()) }
  }

  private static func open(
    bundleID: String, name: String, server: BastionServer, origin: String
  ) throws {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
      // Not a failure to wait out: it will not be installed in a minute either.
      ledger.withLock { $0.clear(bundleID: bundleID) }
      throw Supervisor.SupervisorError.appUnavailable(
        "Bastion is set to open \(bundleID) for \(server.displayName), and it is not installed "
          + "on this Mac. Choose the app again on the server in Bastion.")
    }

    let configuration = NSWorkspace.OpenConfiguration()
    // Behind the app the person is in: a client connecting is no reason to take the keyboard.
    // Not hidden, because some of these apps serve only the documents their windows hold.
    configuration.activates = false
    configuration.addsToRecentItems = false

    hostLog(
      origin, .info, "opening \(name) (\(bundleID)): a client needs it and it was not running")
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
      guard let error else { return }
      let message = "Bastion could not open \(name): \(error.localizedDescription)"
      openFailures.withLock { $0[bundleID] = message }
      ledger.withLock { $0.failed(bundleID: bundleID, now: Date()) }
      hostLog(origin, .error, message)
    }
  }
}

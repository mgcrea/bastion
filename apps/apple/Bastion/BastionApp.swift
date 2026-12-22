import MCPKitWiring
import SupportKitMenuBar
import SupportKitSettings
import SupportKitUI
import SwiftUI

/// Starting the gateway belongs to the app lifecycle, not to the menu: the
/// servers must be reachable whether or not anyone has opened the menu bar
/// item, and `MenuBarExtra` content is built lazily, so it cannot live there.
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    // Screenshot mode, and nothing else this function does.
    //
    // First, and returning: everything below reaches the developer's real
    // machine. `ServerStore` and `ProfileStore` read their files, `DevSeed`
    // mints a gateway token and writes to the Keychain, `Gateway.start()` binds
    // the port the running copy already holds, and Sparkle opens a connection to
    // the network. A capture wants none of it, and the cheapest way to be sure
    // is to never reach any of it.
    //
    // `DockPresence.observe()` still runs: the policy flip it drives is what
    // brings an `LSUIElement` app forward at all, and `HostedWindow` explains
    // why the `activate` inside it is the part that is suppressed.
    if DemoSeed.isEnabled {
      DemoSeed.apply()
      DockPresence.observe()
      DemoSeed.openStagedWindow()
      return
    }

    // The iCloud probe, and then exit. Here for the reason the capture mode
    // above is: before any store loads, the gateway binds or Sparkle reaches
    // the network, so it can run beside the copy somebody is working in. See
    // `ICloudProbe`.
    if ICloudProbe.isRequested { ICloudProbe.run() }
    // The keychain migration's self-test, and then exit. Before the real pass
    // below, which would otherwise move this Mac's own credentials first. See
    // `KeychainSelfTest`.
    if KeychainSelfTest.isRequested { KeychainSelfTest.run() }

    // Every credential across to the data protection keychain, before anything
    // asks for one. A no-op on Debug and once a pass has finished. A pass that
    // keeps an item tries again next launch, and the item goes on working in
    // the meantime through `CredentialStore`'s fallback. See
    // `KeychainMigration`.
    KeychainMigration.run()

    // Before any store loads or saves: sync tells a store file somebody
    // deleted from one a launch rewrote, which a reconcile or a rewire can do
    // before the sync pass runs. See `ConfigSyncEngine.noteFilesAtLaunch`.
    ConfigSyncEngine.shared.noteFilesAtLaunch()

    // Whether this build's notes count as read, decided once and never again.
    //
    // Has to happen before any view can ask `Changelog.hasUnseen`, and has to
    // happen on a launch that is NOT a capture — `DemoSeed` returns above.
    // Without it, a fresh install has no seen-version recorded, every release
    // in the pane looks unread, and Bastion greets somebody who has never run
    // it with an indicator in three places. See `markSeenIfUnset()`.
    Changelog.notes.markSeenIfUnset()

    // Before anything can be logged. `LogStore` publishes rows through two
    // hooks rather than calling the audit log itself, so nothing is kept until
    // this runs — and with the Audit pane untouched `AuditLog` opens no file
    // even once it is listening.
    AuditLog.install()

    // Beside it, and for a related reason: the usage rollup records nothing
    // until this runs, so a build that never calls it writes no file and the
    // privacy claim is trivially true rather than conditionally true.
    CallStats.shared.start()

    // Explicitly, and before anything can ask for a profile.
    //
    // `ProfileStore` publishes a nonisolated snapshot that the connection
    // threads read without hopping to the main actor, and that snapshot is
    // filled by `load()` in its initialiser — so a lazily-constructed store is
    // an empty snapshot, and every request answers "no profile 'prod' for
    // shopify" while `profiles.json` sits on disk with the profile in it.
    // Nothing else on this path touches the store, so nothing else would
    // construct it.
    //
    // Servers first, then profiles: `ProfileStore.load` sets aside a profile
    // naming a server that is not installed, so a profile store built against
    // an empty server snapshot would set aside every profile there is, and the
    // app would start with none until something reloaded it.
    _ = ServerStore.shared
    _ = ProfileStore.shared
    // Before the gateway, for the same reason as the two above: `RemoteEndpoint`
    // reads the published copy off the main thread and never constructs the
    // store, so a listed host would be refused until Settings was first opened.
    _ = InternalHostStore.shared
    // And for the same reason: the supervisor reads which servers wait for a
    // yes from a published copy, so an unconstructed store would let a server
    // that arrived from another Mac run before anybody allowed it.
    _ = ServerApprovalStore.shared
    #if DEBUG
      DevSeed.runIfPresent()
    #endif
    do {
      try Gateway.shared.start()
    } catch {
      hostLog("gateway", .error, error.localizedDescription)
    }

    // Before the pass below, so a sign-in that lands during it is not missed.
    CredentialPresence.startFollowing()
    // After the gateway, because the entries it writes carry the port, and only
    // for clients already pointing at Bastion. A no-op in a Debug build and in
    // every check script that spawns one — see `ClientWiring.autoWires` — and a
    // no-op again on any launch that finds the configs already current.
    ClientWiring.migrateKeyScheme()
    // After that pass brought every list current: from here on, a server
    // another app adds to a switched-on profile is allowed as it lands.
    LockdownWatcher.update()

    // Configuration sync, when switched on: a pass, then listening. After the
    // gateway and the key-scheme migration, because what arrives is applied
    // through the stores, and a store change rewires clients with the port.
    // A no-op on a build that cannot reach iCloud. See `ConfigSyncEngine`.
    ConfigSyncEngine.shared.start()

    // Builds nothing unless the user has already opted in. Sparkle starts a
    // scheduler the moment it is constructed, so this must not be a
    // constructor call guarded by a later check.
    UpdateController.shared.startIfConsented()

    // Puts back a login item the last update dropped. Sparkle replaces the
    // bundle, a registration is a bundle at a path, and this is the first launch
    // where the recorded intent and the service's answer can be compared. After
    // the `DemoSeed` return above, so a capture never registers anything.
    Support.loginItem.healIfNeeded()

    // One observer for every window the app will ever own. Bastion is
    // `LSUIElement`, which is right for the 99% of its life when it is a
    // gateway nobody is looking at and wrong the moment a titled window is on
    // screen — see `DockPresence`.
    DockPresence.observe()

    #if DEBUG
      // For looking at a window without hunting for the menu bar icon, and for
      // capturing one. A menu bar agent has no other way to be told "open your
      // window" from a script.
      if let raw = CommandLine.arguments.first(where: { $0.hasPrefix("--pane=") }),
        let pane = MainPane(rawValue: String(raw.dropFirst("--pane=".count)))
      {
        MainWindowController.show(pane)
      } else if CommandLine.arguments.contains("--window") {
        MainWindowController.show()
      }
      // Arms a REAL trial — the same thirty-minute in-memory window a person
      // gets from the button, not a forged licence. `make smoke` and
      // `make dialect` need to get past the gate, and the honest way to let
      // them is the mechanism that already exists rather than a second one that
      // pretends a key was entered.
      if CommandLine.arguments.contains("--trial") {
        Trial.start()
      }
      // Runs one profile's check and exits with its verdict. See
      // `ServerCheck.runHeadless`.
      if let raw = CommandLine.arguments.first(where: { $0.hasPrefix("--chat=") }) {
        let ask = CommandLine.arguments.first { $0.hasPrefix("--ask=") }
        ChatSession.runHeadless(
          String(raw.dropFirst("--chat=".count)),
          asking: ask.map { String($0.dropFirst("--ask=".count)) })
      }
      if let raw = CommandLine.arguments.first(where: { $0.hasPrefix("--check=") }) {
        ServerCheck.runHeadless(
          String(raw.dropFirst("--check=".count)),
          probing: CommandLine.arguments.contains("--probe"))
      }
      // Walks every page of all three listings and prints them. See
      // `CapabilityStore.runHeadless`.
      if let raw = CommandLine.arguments.first(where: { $0.hasPrefix("--capabilities=") }) {
        CapabilityStore.runHeadless(String(raw.dropFirst("--capabilities=".count)))
      }
    #endif
  }

  /// A click on the Dock icon, or opening the app while it is already running —
  /// which, since Bastion is started by a client's bridge and will be started by
  /// a login item, is what a Finder double-click almost always becomes.
  ///
  /// This is the only path that opens the main window automatically. Doing it
  /// from `applicationDidFinishLaunching` instead would need the app to work out
  /// whether a person or a tool call had started it, and it cannot: an
  /// `.accessory` app never becomes active, so `NSApp.isActive` is false either
  /// way. A cold double-click with the app not running therefore shows only the
  /// menu bar icon; opening it once more gets the window, and that case is rare
  /// precisely because the app is nearly always already up.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    guard !hasVisibleWindows else { return true }
    MainWindowController.show()
    return true
  }

  /// A `bastion://add-server` link another app opened, from its MCP settings. Nothing is added
  /// here: `ServerHandoff` shows what was handed over, and waits for a yes.
  ///
  /// The sender is read from the Apple event the link arrived in, while it is still the
  /// current one, so the sheet can say which app asked. Best effort: an event without a pid
  /// names nobody, and the sheet says "an app on this Mac".
  func application(_ application: NSApplication, open urls: [URL]) {
    let sender = NSAppleEventManager.shared().currentAppleEvent
      .flatMap { $0.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value }
      .flatMap { NSRunningApplication(processIdentifier: $0) }
      .flatMap { app in
        app.localizedName.map {
          ServerHandoff.Sender(name: $0, bundleIdentifier: app.bundleIdentifier)
        }
      }
    for url in urls where url.scheme?.lowercased() == BastionLink.scheme {
      MenuBarPanelWindow.dismiss()
      ServerHandoff.shared.receive(url, from: sender)
    }
  }

  /// Stop the children before the app goes.
  ///
  /// Not merely tidiness. A child that outlives Bastion is a process holding
  /// the user's credentials with nothing supervising it, nothing recording what
  /// it does, and no parent to notice it is there — which is precisely the
  /// state the whole project exists to end.
  func applicationWillTerminate(_ notification: Notification) {
    // The listener first. A request arriving between the two would otherwise
    // spawn a fresh child after `stopAll` had already swept the table.
    Gateway.shared.stop()
    Supervisor.shared.stopAll()
    // The last minute of counters, which the sixty-second timer has not reached.
    // Synchronous on this thread on purpose: there is no later.
    CallStats.shared.flushNow()
    // And the audit records still queued, which the process exiting would
    // otherwise drop: the last calls before a quit are exactly the ones
    // somebody reviewing the log goes looking for.
    AuditLog.settle()
  }
}

@main
struct BastionApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    // The menu bar is the only surface Bastion shows uninvited. It owns two
    // windows all the same, opened only when asked: the main window and
    // Settings. `DockPresence` gives the app a Dock icon for exactly as long as
    // one of them is open, because a titled window with no Dock icon and no app
    // menu is one you cannot get back to.
    MenuBarExtra {
      GatewayMenu()
    } label: {
      MenuBarLabel()
    }
    // A panel, not a column of menu items.
    //
    // The version beside the name, a gateway state that is a green or red glyph
    // rather than a sentence read to the end, a server row carrying its call
    // count on the trailing edge — a `.menu` builder can draw none of them. It
    // renders menu-item primitives and turns everything else into a disabled row
    // of text, which is why the port line was a sentence and the version was
    // nowhere. Cupertino's popover is this shape for the same reason.
    .menuBarExtraStyle(.window)
    // Settings and its ⌘, declared to SwiftUI rather than inserted into
    // `NSApp.mainMenu` by hand.
    //
    // Cupertino did the latter and the item did not survive: SwiftUI installs
    // its own main menu after the delegate returns and builds another whenever
    // the activation policy flips, each one discarding whatever was in the menu
    // it replaced. Re-asserting on `didBecomeActive` and after every policy
    // change did not fix it either — SwiftUI's rebuild lands after those hooks.
    // `DockPresence` flips that policy on every window open and close, so this
    // is not optional here.
    //
    // `.appSettings`, not `after: .appInfo`. Both put an item in the app menu,
    // but only this one is the slot AppKit reserves for Settings, so the
    // separators around it are Apple's rather than ours to guess at.
    .commands {
      CommandGroup(replacing: .appSettings) {
        Button("Settings…") { SettingsWindowController.show() }
          .keyboardShortcut(",", modifiers: .command)
      }

      // The Help menu, from the package the rest of the fleet uses: Report an
      // Issue, Send Feedback and the support page, all three built from
      // `Support.app` rather than typed out here.
      //
      // No help closure. Bastion has no help window to open, and
      // `SupportCommands` takes the action as an optional so an app without one
      // does not have to invent a sheet before it can have a feedback link.
      //
      // Reachable only while there IS a main menu, which for this app means
      // while a window is open — the same condition the Settings item above
      // lives under, for the reason `DockPresence` gives. The popover's "Open
      // Bastion" is the route to it; the popover itself gets no row for this.
      SupportCommands(
        app: Support.app,
        preferIssueTracker: Support.preferIssueTracker
      )
      CommandGroup(after: .help) { CheckForUpdatesCommand() }
    }
  }
}

/// The mark, not an SF Symbol, in one of its two drawn states.
///
/// `MenuBarIcon` is `design/bastion-menubar.svg`, the fort on its own — the same
/// silhouette the app icon carries. `MenuBarIconActive` is
/// `design/bastion-menubar-active.svg`, that fort with its curtain wall standing
/// off it, and it is shown while at least one server is live. Both are pure
/// black plus alpha, so AppKit tints them for light menu bars, dark ones and the
/// highlighted state rather than us shipping six renderings.
///
/// This does not invent a second mark in code, which is why the old single glyph
/// existed: the wall is drawn in `design/`, the two files share the fort to the
/// decimal, and both carry the same downward offset so nothing shifts when the
/// state flips. Swapping a glyph that moved would read as the icon twitching
/// rather than as something happening.
///
/// It is deliberately not a *health* light. A gateway that failed to start says
/// so in the popover and in the main window; this says only whether Bastion is
/// holding anything open on your behalf, which is the fact you cannot get any
/// other way without opening something.
///
/// Read from `Activity`, not `Supervisor.running`, for the reason the popover's
/// rows do: the supervisor's view is a lock-protected snapshot with nothing for
/// SwiftUI to observe, so the icon would be whatever it was when the label was
/// last built.
private struct MenuBarLabel: View {
  private var activity = Activity.shared

  var body: some View {
    let serving = activity.instances.contains(where: \.isLive)
    Image(serving ? "MenuBarIconActive" : "MenuBarIcon")
      // The assets carry template-rendering-intent, but SwiftUI resolves an
      // Image by name without consulting it, so a plain Image ships black-on-
      // black in a dark menu bar. AppKit does the tinting; this only says it may.
      .renderingMode(.template)
      .accessibilityLabel(serving ? "Bastion, serving" : "Bastion")
  }
}

/// The popover behind the menu bar icon.
///
/// A summary that carries the actions which will not wait: the name with its
/// version on one baseline, the gateway's state as a glyph, the running servers
/// as rows, and the entrances along the bottom. Everything that wants explaining
/// — why a server exited, which client called what, what a write gate is — is in
/// the main window or Settings, and stays there.
///
/// The chrome around all of that — the header, the footer row, the width, and
/// the body's scroll cap — is `MenuBarPanel` from `SupportKitMenuBar`, shared
/// with every other menu bar app in the fleet. It used to be written out here,
/// and the comments justifying it had already drifted from the code: two in this
/// file disagreed about the panel's own width. What stays here is what is
/// actually Bastion's: which rows the body draws, and where the two glyphs go.
private struct GatewayMenu: View {
  private var activity = Activity.shared

  var body: some View {
    MenuBarPanel(
      app: Support.app,
      version: AppInfo.shortVersion,
      onOpenApp: { leavePanel { MainWindowController.show() } },
      // The version opens About, which is the pane that says what the number
      // means — build, machine, the copy-for-a-bug-report button. `SettingsPane`
      // keeps it in one section with What's New and Updates for the same
      // reason: which build is this, what did it change, is there a newer one.
      onShowAbout: { leavePanel { SettingsWindowController.show(.about) } },
      footer: MenuBarFooter(
        // Logs is the one destination that earns a standing place beside
        // Settings: every line in the body above is a count of calls, and "what
        // were those calls" is the only question this summary raises and cannot
        // answer. It is also what people arrive with urgently — an agent just
        // did something and they want to see what.
        routes: [
          .logs { leavePanel { MainWindowController.show(.log) } },
          .settings { leavePanel { SettingsWindowController.show() } },
        ],
        // A row that appears once after an update and then goes away, rather
        // than a permanent badge on the version text above. MenuBarExtra builds
        // this content lazily, so the test is re-read every time the panel opens.
        whatsNew: Changelog.hasUnseen
          ? .init(version: AppInfo.version) {
            leavePanel { SettingsWindowController.show(.whatsNew) }
          }
          : nil
      ),
      content: {
        // First, above even the gateway line. Whoever is reading this has just
        // been told by their assistant that a call was refused, and the licence is
        // the reason — the gateway is up and answering, which is precisely why the
        // green line below is not the answer they need.
        EntitlementNotice()

        gatewayStatus

        Divider()

        ServersSection(activity: activity)
      }
    )
  }

  /// Green or red, rather than a sentence you have to read to the end.
  ///
  /// The address stays monospaced, as it is in the main window's sidebar: it is
  /// a thing to be copied into another app's config, not prose.
  @ViewBuilder
  private var gatewayStatus: some View {
    Group {
      if let error = gateway.startupError {
        // The one state where nothing will ever work. It has to be visible from
        // here, because the alternative is a menu bar icon that looks fine and a
        // client that says "connection refused".
        VStack(alignment: .leading, spacing: 4) {
          Label("Not serving", systemImage: "xmark.circle.fill")
            .foregroundStyle(.red)
          Text(error)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      } else {
        Label {
          let address = Text("127.0.0.1:\(String(gateway.port))").monospaced()
          Text("Serving on \(address)")
        } icon: {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green)
        }
        .help("Loopback only")
      }
    }
    // Both branches were unstyled and inherited the default `.body` size,
    // which made this the single largest line in the panel — bigger than
    // the bold "Servers" header. Every other row here is `.caption` or
    // smaller, and the same fact is already `.caption` in the sidebar and
    // in Settings ▸ General.
    .font(.caption)
  }

  /// Observed, not read off `Gateway.shared` directly.
  ///
  /// This is the trap this file warns about twice for `Supervisor` and had
  /// itself fallen into. `Gateway` is lock-protected and `Sendable`, with
  /// nothing for SwiftUI to subscribe to, so reading `Gateway.shared.port`
  /// inside `body` produced a line that was correct only because `MenuBarExtra`
  /// rebuilds its content on every open. A gateway that died while the panel was
  /// on screen went on saying "Serving on 127.0.0.1:…" — the one sentence in the
  /// panel that must never be wrong, since the whole point of the red state is
  /// to beat the client's "connection refused" to the user.
  private var gateway: GatewayStatus { GatewayStatus.shared }
}

/// What is running, capped.
///
/// Four rows and then a link. The popover has no scroll view and its height is
/// bounded by construction, so a machine running eleven servers — which is not
/// hypothetical, it is the situation the whole project exists to end — would
/// otherwise grow a panel taller than the screen. The overflow goes to the
/// Running pane, which is the surface with room for it.
private struct ServersSection: View {
  let activity: Activity

  private static let visible = 4

  var body: some View {
    // Read from `Activity`, not from `Supervisor.running`. The supervisor's view
    // is a lock-protected snapshot taken on whatever thread asks, which is fine
    // for a script and wrong for a panel: SwiftUI has nothing to observe, so the
    // rows would be whatever they were when it was last built.
    let instances = activity.instances

    VStack(alignment: .leading, spacing: 6) {
      Text("Servers").font(.subheadline).bold()

      if instances.isEmpty {
        Text("No servers running.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(instances.prefix(Self.visible)) { instance in
          row(instance)
        }
        if instances.count > Self.visible {
          Button("\(instances.count - Self.visible) more…") {
            leavePanel { MainWindowController.show(.running) }
          }
          .buttonStyle(.link)
          .font(.caption)
        }
      }
    }
  }

  /// Clickable, and to the profile rather than to the server.
  ///
  /// The row already names `<profile> / <server>`, and the profile is the half
  /// that carries everything somebody arrives here wanting: its credentials,
  /// its write gate, the endpoint a client is pointed at. Landing on the server
  /// pane and leaving the reader to find the row again would be answering a
  /// narrower question than the one they asked by clicking.
  ///
  /// `MenuBarRow`, the fleet's panel row, rather than a plain button with a link
  /// pointer: `pointerStyle(.link)` does not show inside a `MenuBarExtra` panel,
  /// so these rows gave no sign of being clickable until the click. Every row
  /// takes the same hover fill, so none reads as the one worth looking at.
  private func row(_ instance: Activity.Instance) -> some View {
    MenuBarRow(help: "Show \(instance.displayName) in Bastion") {
      leavePanel { ProfileReveal.present(profileID: instance.id, serverID: instance.server) }
    } label: {
      rowLabel(instance)
    }
    .accessibilityIdentifier("menubar.server")
  }

  private func rowLabel(_ instance: Activity.Instance) -> some View {
    HStack(spacing: 6) {
      // Grey, not green, for an instance that has exited. The row survives a
      // crash on purpose — "this has restarted four times today" is only visible
      // if it does — and a dead server still reading green is the one thing
      // worse than no row at all.
      Image(systemName: "circle.fill")
        .font(.system(size: 6))
        .foregroundStyle(
          instance.upstreamFailure != nil ? Color.red : instance.isLive ? Color.green : .secondary)
      Text(instance.displayName)
        .lineLimit(1)
        .truncationMode(.middle)
      // Orange, and a word rather than a dot. Writes being on is the fact this
      // panel exists to make impossible to hold wrongly.
      if instance.allowWrites {
        Text("writes")
          .foregroundStyle(.orange)
      }
      Spacer(minLength: 6)
      Text("\(instance.calls) call\(instance.calls == 1 ? "" : "s")")
        .foregroundStyle(.secondary)
        .monospacedDigit()
        // The last thing to give way. A long `<profile> / <server>` should
        // truncate through its middle before the count loses a digit.
        .layoutPriority(1)
    }
    .font(.caption)
  }
}

/// The licence state, and only when it is a problem.
///
/// Nothing at all when licensed. A row that answers "yes, still licensed" every
/// time the panel opens costs space and tells nobody anything; the email it used
/// to carry is in Settings ▸ Licence, which is where somebody checking which key
/// this Mac holds was going anyway.
private struct EntitlementNotice: View {
  @State private var revision = 0

  var body: some View {
    // The licensed case returns EmptyView from the OUTER switch, so it
    // contributes no view at all rather than a zero-height one.
    //
    // It used to sit inside the `TimelineView` below, and that cost every
    // licensed user — which is nearly all of them — a phantom gap. A
    // `TimelineView` wrapping a `VStack` wrapping `EmptyView` measures zero, but
    // it is still a laid-out child of the panel's stack, so the stack allocated
    // spacing on both sides of nothing and the header sat 24pt above the gateway
    // line instead of 12. Nothing about that reads as a layout bug; it reads as
    // a slightly airy panel, which is why it survived so long.
    //
    // It also ran a fifteen-second timer for the lifetime of every panel open,
    // redrawing a view with no countdown in it.
    switch Entitlement.current {
    case .licensed:
      EmptyView()
    case .trial, .refused:
      // A trial that runs out with the popover open must stop claiming twelve
      // minutes left. Fifteen seconds is finer than the minute the text rounds
      // to. The inner switch re-reads the entitlement on each tick, which is
      // what lets a trial expire into `.refused` without reopening the panel.
      TimelineView(.periodic(from: .now, by: 15)) { _ in
        VStack(alignment: .leading, spacing: 12) {
          switch Entitlement.current {
          case .licensed:
            EmptyView()
          case .trial:
            TrialBanner()
            Divider()
          case .refused(let reason):
            LicenseBanner(reason: reason) { revision += 1 }
            Divider()
          }
        }
      }
      .id(revision)
    }
  }
}

/// Unlicensed, with the reason attached and the way out under it.
private struct LicenseBanner: View {
  let reason: String
  /// Called once a trial is armed, so the panel redraws now rather than at the
  /// next tick. Pressing a button and watching nothing happen for fifteen
  /// seconds reads as a broken button.
  var onStartTrial: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(
        "Unlicensed — relayed servers are refused",
        systemImage: "exclamationmark.triangle.fill"
      )
      .foregroundStyle(.orange)
      .font(.caption)
      .fixedSize(horizontal: false, vertical: true)
      Text(reason)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      // True, and load-bearing: the gate is on the relay, not on the app. An
      // unlicensed user can still install servers, set credentials and wire a
      // client, which is what makes the sentence above land at the moment they
      // have something to lose.
      Text("Bastion's own tools, the write gates and Settings are unaffected.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        // The trial leads, and only until it has been used. Somebody reading
        // this has just had a call refused; the useful offer is the one that
        // makes it work in the next ten seconds, not the one that opens a
        // checkout.
        //
        // Reachable only from here, as it was before. A trial that armed itself
        // when a bridge launched the app would burn in a window nobody was
        // watching.
        if !Trial.hasRun {
          Button("Start a \(Int(Trial.duration / 60))-minute trial") {
            Trial.start()
            onStartTrial()
          }
          .buttonStyle(.glassProminent)
          Button("Enter a key…") { leavePanel { SettingsWindowController.show(.licence) } }
            .buttonStyle(.glass)
        } else {
          Button("Enter a licence key…") { leavePanel { SettingsWindowController.show(.licence) } }
            .buttonStyle(.glassProminent)
        }
      }
      .controlSize(.small)
    }
  }
}

/// The trial, while it is running.
///
/// Deliberately not styled as a warning. Nothing is wrong — everything is
/// working, on purpose — and the orange triangle belongs to the state where it
/// is not.
private struct TrialBanner: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("Trial · \(Trial.remainingText)", systemImage: "clock")
        .foregroundStyle(.blue)
        .font(.caption)
      Text(
        """
        Every server is relaying. When the window closes they stop answering, \
        and your client will report the calls refused.
        """
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      // Gated exactly as `LicensePane` gates the identical button. `isSelling`
      // is compiled in, so a build made while the store is closed would
      // otherwise offer a licence here and not there — two answers to one
      // question, in the same app, on the same launch.
      if LicenseLinks.isSelling {
        Button("Buy a licence…") { NSWorkspace.shared.open(LicenseLinks.buy) }
          .buttonStyle(.glassProminent)
          .controlSize(.small)
      }
    }
  }
}

/// Close the menu bar panel, then open one of Bastion's own windows.
///
/// The panel closes itself only when the app resigns active, and opening one of
/// its own windows never makes it resign, so every route out of the panel left
/// it hanging over the window it had just opened. The order matters:
/// `MenuBarPanelWindow` finds the panel as the key window that cannot become
/// main, and once the new window is key there is nothing left for it to find.
@MainActor
private func leavePanel(then open: () -> Void) {
  MenuBarPanelWindow.dismiss()
  open()
}

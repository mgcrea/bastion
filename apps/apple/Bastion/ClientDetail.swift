import SwiftUI
import UniformTypeIdentifiers

/// One MCP client, and the file Bastion is about to write into.
///
/// This was a window listing all four clients at once. As a detail pane it can
/// afford to say the thing the list could only summarise in one sentence:
/// exactly which entries would be written, under which keys, pointing where, and
/// what is under each of those keys right now. The whole feature writes into
/// files somebody else owns — `~/.claude.json` here holds nine global servers and
/// ninety-eight project blocks — so the pane's job is as much reassurance as
/// action.
///
/// It also reports on the part of the file Bastion does **not** write. A config
/// still holding hand-configured servers is one where those servers carry no
/// token, no per-profile write gate and no line in the activity log, and this is
/// the only screen in the app with the file open.
struct ClientDetail: View {
  let client: ClientWiring.Client

  @State private var result: String?
  /// The keys a refused Configure named. Non-empty is the alert being up.
  @State private var collision: [String] = []
  /// The foreign entry whose removal is waiting to be confirmed.
  @State private var pending: Removal?
  /// Narrows the project list. Claude Code has ninety-eight folders in it.
  @State private var projectFilter = ""

  /// This client's answer to "do you load tool schemas on demand", as the same
  /// ""/"true"/"false" tag `ProfileEditor` and `ServerDetail` use for their
  /// tri-states — `@AppStorage` has no clean binding for a `Bool?`, and the tag
  /// vocabulary already exists in this app.
  ///
  /// Read through `ToolFacade.clientOverrideKey`, which is also what the gateway
  /// reads, so there is one key rather than a constant here and a matching one
  /// there. Not in `profiles.json`: it is a fact about this client, and a
  /// profile feeds several at once.
  @State private var defersOverride = ""

  /// Every profile, which is what the pane draws keys from — not what Configure
  /// writes. A withheld profile keeps its key, because the file may still hold
  /// an entry under it and this pane's job is to say what is in the file.
  /// Scoped profiles are not among them: they belong in project blocks, and the
  /// Workspaces card reports those. A scoped profile a workspace also makes
  /// global in this client is.
  private var profiles: [Profile] {
    WorkspaceStore.shared.globalOnly(ProfileStore.shared.profiles, for: client.id)
  }

  /// The profiles Configure writes to the global block, and the only ones the
  /// audit is taken over.
  private var writable: [Profile] {
    WorkspaceStore.shared.globalOnly(ProfileStore.shared.forClients, for: client.id)
  }

  /// One entry Bastion would write — or one it wrote and no longer would — and
  /// what is under its key right now.
  private struct Row {
    let profile: Profile
    let key: String
    let state: ClientWiringMerge.EntryState
    let reach: String
    /// The client has this entry, and has switched it off.
    ///
    /// Not an `EntryState` case. `enabled` is a key only Codex has, and adding
    /// it to the audit would make four JSON clients carry a state describing
    /// something their files cannot say.
    var isDisabled = false
    /// Why Bastion would refuse every request under this entry, when it would.
    /// The entry still points at Bastion, so it would audit as configured. Kept
    /// out of the audit, and taken out of the file by the next write.
    var withheld: ClientEligibility.Withheld?
  }

  /// Which entry a Remove button names, and where it lives.
  private struct Removal {
    let key: String
    /// A Claude Code project folder, or `nil` for the global scope.
    let folder: String?
  }

  /// Everything this pane knows about the config, from one read of it.
  private struct Snapshot {
    var status: ClientWiring.Status
    var rows: [Row]
    var others: [ClientWiringMerge.ForeignEntry]
    /// Entries of ours that no profile serves any more.
    var stale: [ClientWiringMerge.StaleEntry]
    var projects: [(folder: String, entries: [ClientWiringMerge.ForeignEntry])]
    var hasOurEntries: Bool
    /// Each project folder Bastion writes for this client, and the state of
    /// each entry there. Empty for clients without project scope.
    var scoped: [ClientWiring.ProjectFolderState] = []
  }

  /// Rebuilt on every redraw rather than cached. The file belongs to another
  /// application that may have rewritten it a second ago, so a remembered status
  /// is a claim about a file this app does not own and did not watch.
  ///
  /// One read, though. The status, the per-entry states, the foreign entries and
  /// "is there anything of ours to remove" used to be four independent computed
  /// properties, each opening a large JSON file on every pass — and each free to
  /// disagree with the others about what was in it.
  private func read() -> Snapshot {
    // As in `ClientDot`, and for the same reason: this subscribes the pane to
    // Bastion's own writes rather than leaving it to redraw by luck. The result
    // string happened to do it for Configure; nothing did it for a write made
    // from anywhere else.
    _ = ClientConfigRevision.shared.value
    let profiles = profiles
    let withheld = ProfileStore.shared.withheldFromClients
    // Keyed off the full list, and identical to `keys(for: writable)` for every
    // profile in both: a key reads the profile's own name and server id and
    // nothing else, so which profiles happen to be in the list it was computed
    // from cannot change any of them. Written this way so a row for a withheld
    // profile names the key its entry is actually filed under.
    let keys = ClientWiring.keys(for: profiles)
    let ordered =
      profiles
      .compactMap { profile -> (profile: Profile, key: String)? in
        keys[profile].map { (profile, $0) }
      }
      .sorted { $0.key < $1.key }

    // What the rows say when there is no file to compare them against. Not an
    // empty list: "here is what would be written" is the useful answer for a
    // client that has never been configured.
    func unread(_ status: ClientWiring.Status) -> Snapshot {
      Snapshot(
        status: status,
        // Withheld profiles drop out here. There is no file to hold an entry for
        // one, and `withheldNote` says what is left out.
        rows: ordered.filter { withheld[$0.profile] == nil }.map {
          Row(
            profile: $0.profile, key: $0.key, state: .missing,
            reach: reachLine(for: $0.profile))
        },
        others: [], stale: [], projects: [], hasOurEntries: false)
    }

    guard client.isInstalled else { return unread(.notInstalled) }
    guard ClientWiring.hasConfig(client) else { return unread(.audited(.notConfigured)) }
    let config: ClientWiring.Config
    do {
      config = try ClientWiring.read(client)
    } catch {
      return unread(.unreadable(error.localizedDescription))
    }

    let servers = config.servers
    let rows = ordered.compactMap { item -> Row? in
      let state = ClientWiringMerge.state(
        of: servers, key: item.key,
        reach: ClientWiring.reach(for: item.profile, transport: client.transport))
      let withheld = withheld[item.profile]
      // A withheld profile earns a row only for an entry of ours that is really
      // in this file, since Bastion is refusing every request it produces. Not
      // for `.missing`, which would be a row promising a write Configure will
      // not make; and not for `.foreign`, which is somebody else's server and is
      // already listed, with its own Remove, further down the pane.
      if withheld != nil {
        switch state {
        case .missing, .foreign: return nil
        case .matches, .stale: break
        }
      }
      return Row(
        profile: item.profile, key: item.key, state: state,
        reach: reachLine(for: item.profile),
        isDisabled: config.disabled.contains(item.key),
        withheld: withheld)
    }
    return Snapshot(
      // The same states the rows draw, reduced. The header sentence and the
      // badges cannot disagree because there is only one computation.
      //
      // Minus the withheld profiles: an entry Bastion refuses to serve and
      // refuses to write is not a thing this client is missing.
      status: .audited(
        ClientWiringMerge.audit(
          states: rows.filter { $0.withheld == nil }
            .map { (key: $0.key, label: $0.profile.serverID, state: $0.state) })),
      rows: rows,
      others: ClientWiringMerge.foreignEntries(in: servers),
      // Read against every profile that exists rather than the writable ones:
      // a withheld profile still exists, and the row above already says why its
      // entry is going.
      stale: ClientWiringMerge.staleEntries(in: servers, serving: ClientWiring.serving),
      // Claude Code's alone. Codex keeps its project scope in a
      // `.codex/config.toml` inside each repository rather than a block in this
      // file, so there is nothing here to list -- and a card that rendered
      // anyway would be describing servers this file does not hold.
      // Called rather than passed as a function reference: `map` takes a
      // non-isolated closure, so handing it a main-actor method leaves the
      // isolation to be inferred at the call. `read()` is already on the main
      // actor, which is where this belongs.
      projects: config.root.map { ClientWiringMerge.foreignProjectEntries(in: $0) } ?? [],
      // Including entries for a profile that no longer exists, which is exactly
      // the case worth being able to clean up.
      hasOurEntries: servers.values.contains { ClientWiringMerge.isOurs($0) }
        || (client.writesProjectBlocks
          && config.root.map(ClientWiringMerge.hasOurProjectEntries) == true)
        || !ProjectFileLedger.folders(client.id).isEmpty,
      scoped: client.projectFiles != nil
        ? ClientWiring.projectFolderStates(client) : scopedFolders(config.root ?? [:]))
  }

  /// What `ClientWiring.projectEntries` would write, against what each project
  /// block holds now.
  private func scopedFolders(_ root: [String: Any]) -> [ClientWiring.ProjectFolderState] {
    let plan = ClientWiring.projectEntries(for: client)
    return plan.keys.sorted().map { folder in
      let servers = ClientWiringMerge.projectScopeServers(in: root, folder: folder) ?? [:]
      let rows = (plan[folder] ?? [:]).sorted { $0.value < $1.value }.map { profile, key in
        (
          key: key,
          state: ClientWiringMerge.state(
            of: servers, key: key,
            reach: ClientWiring.reach(for: profile, transport: client.transport))
        )
      }
      return ClientWiring.ProjectFolderState(folder: folder, rows: rows, note: nil)
    }
  }

  var body: some View {
    let snapshot = read()

    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        header(snapshot)
        fileCard
        entriesCard(snapshot)
        // What Bastion wrote, then what it left alone, and only then what any
        // of it costs. "The servers you configured by hand are left exactly as
        // they are" is the claim this pane is captioned with, and its evidence
        // is `othersCard` — which belongs beside the entries it contrasts with
        // rather than three cards below them. The context ranking that used to
        // sit here grew tall enough to push it out of the frame entirely.
        if !snapshot.stale.isEmpty { staleCard(snapshot) }
        if !snapshot.others.isEmpty { othersCard(snapshot) }
        if !snapshot.scoped.isEmpty { workspacesCard(snapshot) }
        if !snapshot.projects.isEmpty { projectsCard(snapshot) }
        if client.id == "claude-desktop" { accountSkillsCard }
        contextCard(snapshot)
        // Hidden under a capture: it reads settings.json from the real home
        // directory, which no golden screenshot may depend on.
        if ClientWiring.supportsLockdown(client), !DemoSeed.isEnabled {
          ClientLockdownCard(client: client)
        }
        callsCard
        if let result {
          Text(result)
            .font(.caption).foregroundStyle(.secondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(16)
    }
    .alert(
      removalTitle,
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    ) {
      Button("Cancel", role: .cancel) {}
      Button("Remove", role: .destructive) { if let pending { remove(pending) } }
    } message: {
      Text(removalMessage)
    }
    .alert(
      collisionTitle,
      isPresented: Binding(get: { !collision.isEmpty }, set: { if !$0 { collision = [] } })
    ) {
      Button("Cancel", role: .cancel) {}
      Button("Change the prefix…") { SettingsWindowController.show(.general) }
      Button("Overwrite anyway", role: .destructive) { wire(force: true) }
    } message: {
      Text(collisionMessage)
    }
  }

  // MARK: - The refusal

  private var collisionTitle: String {
    let what: String = collision.count == 1 ? "an entry" : "\(collision.count) entries"
    return "Overwrite \(what) in \(client.configURL.lastPathComponent)?"
  }

  /// Written out rather than inlined into the alert: it names what is about to
  /// be destroyed, which is the one sentence in this pane worth being sure of.
  private var collisionMessage: String {
    let one: Bool = collision.count == 1
    let names: String = collision.joined(separator: ", ")
    let verb: String = one ? "was" : "were"
    let those: String = one ? "that server" : "those servers"
    return
      "\(names) \(verb) not written by Bastion. Overwriting replaces \(those) with Bastion's own. "
      + "The previous file is kept as \(backupName)."
  }

  // MARK: - The removal

  private var removalTitle: String {
    "Remove '\(pending?.key ?? "")' from \(client.configURL.lastPathComponent)?"
  }

  /// Names the one key, where it lives, and what survives. The same care the
  /// collision alert takes, for the same reason: this writes somebody else's
  /// file, and this time it takes something out of it.
  private var removalMessage: String {
    guard let pending else { return "" }
    let scope: String =
      pending.folder.map { "the project block for \(abbreviate($0))" }
      ?? "the '\(client.rootKey)' key"
    return
      "'\(pending.key)' is taken out of \(scope) in \(client.configURL.path). Nothing else in "
      + "the file changes, and the previous version is kept as \(backupName). Restart "
      + "\(client.displayName) afterwards."
  }

  private var backupName: String {
    "\(client.configURL.lastPathComponent).bastion-backup"
  }

  // MARK: - Header

  private func header(_ snapshot: Snapshot) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        ClientIconView(client: client, size: 28)
        Text(client.displayName)
          .font(.title2).bold()
      }

      HStack(spacing: 8) {
        Circle().fill(ClientWiring.tint(snapshot.status)).frame(width: 8, height: 8)
        Text(snapshot.status.summary).font(.callout)
        Spacer()
      }

      if let caveat = client.caveat {
        // Claude Desktop's, and the reason `bastion-bridge` exists at all:
        // every entry in that file is a `command`, so there is no URL to give
        // it.
        Text(caveat)
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      // A config directory Bastion found but has never written.
      //
      // Worth a line of its own because the state is invisible otherwise: a
      // profile populated by copying entries out of another one LOOKS wired —
      // `isOurs` claims every entry, and the dot is the same amber a genuinely
      // half-configured client gets — while `rewire` is deliberately leaving it
      // alone. Without this, the file silently stops tracking profile changes
      // and nothing on screen says why.
      if !ClientWiring.isAdopted(client) && snapshot.hasOurEntries {
        Label(
          "Bastion has not written this file, so it is left out of automatic updates. "
            + "Configuring it renames the entries to Bastion's current scheme and issues this "
            + "profile its own token.",
          systemImage: "info.circle"
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }

      let holdsWithheld = snapshot.rows.contains { $0.withheld != nil }
      let isEmptied = ClientWiring.isEmptied(client)
      HStack(spacing: 8) {
        Button("Configure") { wire() }
          .disabled((writable.isEmpty && !holdsWithheld) || !client.isInstalled)
        // Named, because it is no longer the only Remove on this screen: every
        // foreign entry below carries one that takes out exactly that entry.
        // Offered only when there is something of ours to take out — a "Remove"
        // that rewrites a config to make no change is a write to somebody
        // else's file for nothing. Or when Bastion is waiting to put some back,
        // which this is the way to stop.
        Button("Remove Bastion's entries") { unwire() }
          .disabled(!snapshot.hasOurEntries && !isEmptied)
        Button("Reveal in Finder") { ClientWiring.reveal(client) }
          .disabled(!client.isInstalled)
        Spacer()
      }

      if profiles.isEmpty {
        Text("No profiles yet. A client can only be wired to something that exists.")
          .font(.caption).foregroundStyle(.secondary)
      } else if writable.isEmpty {
        Text(
          "Every profile is switched off or missing credentials. "
            + (holdsWithheld
              ? "Configure takes their entries out."
              : isEmptied
                ? "Bastion adds them here when they can be used. Remove Bastion's entries stops that."
                : "Nothing to write.")
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  // MARK: - The file

  private var fileCard: some View {
    Card(title: "Config file") {
      VStack(alignment: .leading, spacing: 6) {
        // The path, always. Someone about to let an app write to a config is
        // owed the name of the file.
        Text(client.configURL.path)
          .font(.system(.caption, design: .monospaced))
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)

        Text(
          "Bastion writes only the entries below, under the '\(client.rootKey)' key. Everything "
            + "else in the file is left byte-for-byte alone, and the previous version is saved "
            + "beside it as \(backupName) first."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  // MARK: - Whether this client needs the tool facade

  /// The second half of "load tools on demand", stated about the client rather
  /// than about the facade.
  ///
  /// Phrased that way deliberately. "Send this client the three tools" would
  /// read as overriding the profile, which it does not — the facade applies only
  /// when the profile asks for it AND the client cannot defer by itself — while
  /// a statement about the client makes that `and` self-evident.
  ///
  /// Shown for every client, not only the ones `ToolFacade` has an entry for. A
  /// control that appeared only where the table already says yes would hide the
  /// case it exists for in the other direction: a client that starts deferring
  /// before Bastion learns it has.
  private func contextCard(_ snapshot: Snapshot) -> some View {
    let key = ToolFacade.clientOverrideKey(client.id)
    let table = ToolFacade.clientsDeferringSchemas.contains(client.family)
    // Resolved from the @State tag rather than re-read from the defaults
    // domain, so the verdict below moves with the picker in the same frame the
    // user clicks it. `Bool("")` is nil, which is the Default position falling
    // through to the table — the same resolution the gateway performs.
    let defers = ToolFacade.clientDefersSchemas(client.id, override: Bool(defersOverride))
    return Card(title: "Context") {
      VStack(alignment: .leading, spacing: 6) {
        // NOT "Loads tool schemas on demand". That was one word away from the
        // profile switch's "Load tools on demand" and meant close to the
        // opposite at the point of use — there it says Bastion fronts the
        // server, here it says Bastion does not have to. The first person to
        // read it took it the wrong way round.
        Picker(
          "Fetches tool schemas itself",
          selection: Binding(
            get: { defersOverride },
            set: {
              defersOverride = $0
              // "" is Default, and it has to REMOVE the key rather than store an
              // empty string: `ToolFacade` resolves an absent value to the table
              // and would read a stored "" the same way, but a defaults domain
              // full of empty strings is one somebody has to explain later.
              if $0.isEmpty {
                UserDefaults.standard.removeObject(forKey: key)
              } else {
                UserDefaults.standard.set($0, forKey: key)
              }
            })
        ) {
          Text("Default (\(table ? "yes" : "no"))").tag("")
          Text("Yes").tag("true")
          Text("No").tag("false")
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .fixedSize()

        // The consequence, on its own line and in the body font. It was a
        // clause in the middle of the caption below, which is where nobody
        // read it: the setting states a fact about the client, and what
        // somebody actually came here to learn is what Bastion does about it.
        Text(contextVerdict(defers))
          .font(.callout)
          .fixedSize(horizontal: false, vertical: true)

        if let bill = contextBill(snapshot, defers: defers) {
          Text(bill)
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

          // Which server the sentence above is actually about. The total was
          // the only thing on screen, and a total is the one number nobody can
          // act on: two of these are usually most of it, and until they were
          // ranked there was no way to see which two.
          let rows = billRows(snapshot, defers: defers).rows
          let heaviest = rows.map(\.sentBytes).max() ?? 0
          if rows.count > 1, heaviest > 0 {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(rows) { row in
                RankedBar(
                  label: row.displayName,
                  fraction: Double(row.sentBytes) / Double(heaviest),
                  value: ToolCost.short(ToolCost.tokens(bytes: row.sentBytes)),
                  caption: row.isFronted
                    ? "\(row.facadeToolCount) tools instead of \(row.toolCount)"
                    : "\(row.toolCount) tools",
                  partial: row.partial,
                  help: ToolCost.phrase(bytes: row.sentBytes, partial: row.partial))
              }
            }
            .padding(.top, 2)
          }
        }

        Text(contextDetail(defers))
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    // `initial: true` and keyed on the CLIENT, not just on appearing. The pane
    // used to be reused from Claude Code to Cursor with its `@State`, which left
    // the picker showing the previous client's answer. `MainWindow` now gives
    // each client its own pane; this stays keyed so it cannot come back.
    .onChange(of: client.id, initial: true) {
      let stored = UserDefaults.standard.string(forKey: ToolFacade.clientOverrideKey(client.id))
      defersOverride = stored ?? ""
    }
  }

  /// What Bastion does about it, which is the whole reason to open this card.
  private func contextVerdict(_ defers: Bool) -> String {
    defers
      ? "Bastion serves \(client.displayName) the real list — it is never fronted."
      : "Profiles with 'Load tools on demand' on are fronted with Bastion's three tools."
  }

  /// Why, and how to disagree. The verdict above carries the answer, so this is
  /// free to be the smaller print it looks like.
  /// What this client is actually sent, added up across the entries above.
  ///
  /// The number nobody could see. Every server pane already quotes its own
  /// figure and each one looks survivable alone; a client wired to five of them
  /// pays the sum, on every connect, and nothing in the app added them up. This
  /// is the pane that can: the rows are already read, so it costs a dictionary
  /// lookup each and no extra IO — `ClientWiring.status(of:profiles:)` opens
  /// seven config files with no caching, which is why this belongs here and not
  /// on a server row that redraws.
  ///
  /// Only the entries actually written into the file, and only those whose
  /// server is on: a row Bastion WOULD write is not a row this client is being
  /// sent anything for.
  ///
  /// Says "measured" rather than implying completeness. `ToolCostStore` holds a
  /// figure only for a profile something has actually listed, so a client wired
  /// to a server that has never started contributes nothing and the total is a
  /// floor. Naming the count is what keeps that honest.
  /// The rows behind the sentence, so the decomposition under it cannot
  /// disagree with it.
  ///
  /// The loop that used to live inside `contextBill` computed every one of these
  /// and threw all but the two totals away. `ContextBill` holds the rule now, so
  /// the statistics pane ranks servers with the same arithmetic this bills them
  /// with.
  private func billRows(_ snapshot: Snapshot, defers: Bool) -> (rows: [ContextBill.Row], live: Int)
  {
    let live = snapshot.rows.filter { $0.state == .matches && !$0.isDisabled && $0.withheld == nil }
    let rows = live.compactMap { ContextBill.row(profile: $0.profile, defers: defers) }
    return (rows.sorted { ($0.sentBytes, $0.profileID) > ($1.sentBytes, $1.profileID) }, live.count)
  }

  /// Shared with the Stats pane and `ServerDetail`, so the range means one
  /// thing everywhere it appears.
  @AppStorage(StatsRange.defaultsKey) private var statsRange = StatsRange.month.rawValue

  private func contextBill(_ snapshot: Snapshot, defers: Bool) -> String? {
    let (rows, live) = billRows(snapshot, defers: defers)
    guard !rows.isEmpty, live > 0 else { return nil }

    let full = rows.reduce(0) { $0 + $1.fullBytes }
    let fronted = rows.reduce(0) { $0 + $1.sentBytes }
    // A partial listing poisons every total it is in: the gateway read one page
    // of an unknown number, so the sum is a floor and the sentence has to say
    // "at least". This was read only as a fronting trigger until the ranking
    // needed it, and the sentence had been quietly claiming "about" for a figure
    // it could not claim that for.
    let partial = rows.contains { $0.partial }

    let scope =
      rows.count == live
      ? "\(rows.count) wired profile\(rows.count == 1 ? "" : "s")"
      : "\(rows.count) of \(live) wired profiles measured so far"

    if defers {
      // No alarm, and no false comfort either. A deferring client IS sent all of
      // this; what it does not do is hold it in the model's context, and the
      // distinction is the entire reason it is exempt from the facade.
      return
        "Across \(scope), \(client.displayName) is sent "
        + "\(ToolCost.phrase(bytes: full, partial: partial)) of tool definitions and loads "
        + "each schema on demand, so its context holds the names at most."
    }
    guard fronted < full else {
      return
        "Across \(scope), \(client.displayName) is sent "
        + "\(ToolCost.phrase(bytes: fronted, partial: partial)) of tool definitions on "
        + "every connect, and holds them for the whole conversation."
    }
    return
      "Across \(scope), \(client.displayName) is sent "
      + "\(ToolCost.phrase(bytes: fronted, partial: partial)) of tool definitions on "
      + "every connect, down from \(ToolCost.short(ToolCost.tokens(bytes: full))) — the servers "
      + "loading on demand account for the difference."
  }

  private func contextDetail(_ defers: Bool) -> String {
    guard defers else {
      // NOT "is sent every tool definition", which is what this said until
      // 2026-09-08 about every client off the list — Claude Desktop included,
      // which turned out to defer. Bastion cannot see deferral from here, so
      // the only honest sentence is one about what Bastion has watched.
      //
      // The hatch belongs on THIS branch, and used to be withheld from it. A
      // client that starts deferring before Bastion learns it has is the case
      // nobody can report, and it is the case this pane exists for: the person
      // reading it is looking at the client Bastion is about to get wrong.
      return "Bastion has not watched \(client.displayName) defer, so it is treated as a client "
        + "that holds every tool definition for the whole conversation. Set this to Yes if you "
        + "can see it loading schemas on demand."
    }
    let base =
      "\(client.displayName) fetches a tool's schema when it needs one, so fronting it would "
      + "buy back the names and take its own tool search with it."
    // The env var, the base URL and the version are things Bastion cannot see,
    // and they are Claude Code's alone. Naming them under any other client on
    // the list — Claude Desktop, whose deferral has no user-visible switch —
    // would be advice that does not apply.
    guard client.family == ClaudeProfiles.family else { return base }
    return base
      + " Set this to No if you have turned that off — ENABLE_TOOL_SEARCH=false, a custom "
      + "ANTHROPIC_BASE_URL, or a version before 2.1.191."
  }

  // MARK: - What gets written

  private func entriesCard(_ snapshot: Snapshot) -> some View {
    Card(title: "Entries") {
      VStack(alignment: .leading, spacing: 10) {
        if snapshot.rows.isEmpty {
          Text("Nothing to write.")
            .font(.callout).foregroundStyle(.secondary)
        } else {
          ForEach(snapshot.rows, id: \.profile) { row in
            entryRow(row)
            if row.profile != snapshot.rows.last?.profile { Divider() }
          }
        }
        if let note = withheldNote(snapshot) {
          Divider()
          Text(note)
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !snapshot.rows.isEmpty {

          Divider()
          // The sentence that makes writing another app's config defensible at
          // all. What leaks if this file leaks is a revocable loopback token,
          // not a brokerage refresh token.
          Text(
            "Each entry carries a bearer token issued to \(client.displayName), and never a "
              + "credential. Credentials stay in the Keychain."
          )
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  /// The profiles left out of this file, so one that is not there does not read
  /// as forgotten.
  private func withheldNote(_ snapshot: Snapshot) -> String? {
    let shown = Set(snapshot.rows.map(\.profile))
    let withheld = ProfileStore.shared.withheldFromClients
    // Workspace profiles too, where the client gets them per folder.
    let candidates = client.hasProjectScope ? ProfileStore.shared.profiles : profiles
    let names = candidates.filter { !shown.contains($0) }.sorted { $0.id < $1.id }
      .compactMap { profile in withheld[profile].map { "\(profile.id) (\($0.label))" } }
    guard !names.isEmpty else { return nil }
    return "Left out until they can be used: \(names.joined(separator: ", "))."
  }

  private func entryRow(_ row: Row) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(row.key)
          .font(.system(.caption, design: .monospaced)).bold()
          .textSelection(.enabled)
        Spacer(minLength: 8)
        // In place of the wiring's own badge: the wiring is not what is wrong.
        if let withheld = row.withheld {
          Badge(withheld.label, tint: .secondary)
        } else {
          stateBadge(row.state)
        }
      }
      Text(row.reach)
        .font(.system(.caption2, design: .monospaced))
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      // Only the states with something to add. "configured" and "not written"
      // are fully said by the badge, and a sentence repeating a badge is noise
      // on a pane that already has a lot to say.
      switch row.state {
      case .stale(let where_):
        // Configure removes a withheld row rather than rewriting it, and the
        // sentence below says so.
        if row.withheld == nil {
          Text("Points at \(where_) right now. Configure rewrites it.")
            .font(.caption2).foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        }
      case .foreign(let what):
        Text(
          "Already taken by \(what ?? "an entry Bastion did not write"). Configure will refuse "
            + "rather than replace it."
        )
        .font(.caption2).foregroundStyle(.red)
        .fixedSize(horizontal: false, vertical: true)
      case .matches, .missing:
        EmptyView()
      }
      // The blind spot this pane CAN see, unlike Claude Desktop's. An entry the
      // client has switched off still points where it should, so it audits as
      // configured while the client runs none of it -- but unlike a silently
      // dropped config, the fact is a key in the file.
      if row.isDisabled, row.withheld == nil {
        Text(
          "\(client.displayName) has this entry switched off. Configure turns it back on."
        )
        .font(.caption2).foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
      }
      // Listed rather than hidden, because it is in the file whether this pane
      // draws it or not, and this is the only screen that reads the file.
      if let withheld = row.withheld {
        Text(
          "Requests under this entry are refused: \(withheld.reason). Configure takes it out, "
            + "and Bastion puts it back when it can be used."
        )
        .font(.caption2).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    // Dimmed the same way the servers list dims a switched-off server, so the
    // two screens say the same thing about it without either having to explain
    // the other.
    .opacity(row.withheld == nil ? 1 : 0.55)
  }

  /// The per-entry counterpart to the header dot, in the same colours, so a row
  /// and the sidebar never describe the same file differently.
  @ViewBuilder
  private func stateBadge(_ state: ClientWiringMerge.EntryState) -> some View {
    switch state {
    case .matches: Badge("configured", tint: .green)
    case .missing: Badge("not written", tint: .secondary)
    case .stale: Badge("points elsewhere", tint: .red)
    case .foreign: Badge("taken", tint: .red)
    }
  }

  private func reachLine(for profile: Profile) -> String {
    switch ClientWiring.reach(for: profile, transport: client.transport) {
    case .http(let url): url
    case .bridge(let command, let args): ([command] + args).joined(separator: " ")
    }
  }

  /// What Bastion left behind: entries it wrote for profiles that no longer
  /// exist.
  ///
  /// Its own card rather than rows in `entriesCard`, because a row there is
  /// keyed by a profile and these have none — that is the whole definition of
  /// them. And above `othersCard` rather than below, because this is Bastion's
  /// own mess and that one is the evidence that everybody else's is left alone;
  /// the two read in the wrong order if the apology comes after the claim.
  ///
  /// Conditional, so the pane a correctly wired client shows is unchanged and
  /// `othersCard` keeps its position in the common case.
  private func staleCard(_ snapshot: Snapshot) -> some View {
    let count = snapshot.stale.count
    return Card(title: "Stale entries (\(count))") {
      VStack(alignment: .leading, spacing: 10) {
        Text(
          "Bastion wrote \(count == 1 ? "this entry" : "these entries") and no profile serves "
            + "\(count == 1 ? "it" : "them") any more. \(client.displayName) still sends "
            + "\(count == 1 ? "its" : "their") requests to the gateway, which refuses every one. "
            + "Removing \(count == 1 ? "it" : "them") leaves every other entry in the file alone."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        ForEach(snapshot.stale, id: \.key) { entry in
          Divider()
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
              Text(entry.key)
                .font(.system(.caption, design: .monospaced)).bold()
                .textSelection(.enabled)
              // The endpoint rather than the whole URL: what makes this entry
              // stale is the profile it names, and that is the half worth
              // reading against the profiles that exist.
              Text(
                entry.endpoint.map { "no profile serves \($0)" }
                  ?? "this entry names no profile at all"
              )
              .font(.system(.caption2, design: .monospaced))
              .foregroundStyle(.secondary)
              .lineLimit(2).truncationMode(.middle)
              .textSelection(.enabled)
            }
            Spacer(minLength: 8)
          }
        }

        Divider()
        // The list above is a true statement about THIS instance's profiles,
        // which in a Debug build is not the set these entries were written
        // from. Shown rather than hidden, because a developer exercising this
        // path needs to see what it found — and refused rather than offered,
        // because the same disagreement that makes the list wrong makes the
        // button destructive.
        if !ClientWiring.profilesAreAuthoritative {
          Text(
            "This build keeps its own profiles, separate from the installed Bastion that wrote "
              + "these entries, so the list above is computed from the wrong set. Removing is "
              + "switched off here. Run the installed app, or pass "
              + "-trustProfilesForStaleEntries YES to override."
          )
          .font(.caption2).foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Spacer()
          Button("Remove stale entries") { removeStale(count) }
            .controlSize(.small)
            .disabled(!ClientWiring.profilesAreAuthoritative)
        }
      }
    }
  }

  // MARK: - What Bastion did not write

  /// The servers in this file that go around Bastion.
  ///
  /// The point of the app, stated against somebody's actual config: these are
  /// the ones the client starts itself, and everything Bastion offers — one
  /// token per client, a write gate per profile, one activity log — is exactly
  /// what they do not have. Removing one is the last step of moving it over, so
  /// the button is here rather than in a client's own settings screen.
  /// What this client actually pulled through.
  ///
  /// **Last**, for the same fold reason `ServerDetail`'s usage card is: this is
  /// the tallest pane in the app, and the evidence for the plate's claim that
  /// hand-configured servers are left alone is `othersCard`. Anything inserted
  /// above it pushes that evidence further down a pane that already overflows.
  ///
  /// A measurement, where `contextCard` above is a forecast. That one answers
  /// what this client is sent on every connect; this answers what it went on to
  /// ask for. They are never added together and they never share a card.
  @ViewBuilder private var callsCard: some View {
    let range =
      DemoSeed.isEnabled ? DemoSeed.statsRange : StatsRange(rawValue: statsRange) ?? .month
    // Bastion's own server included: this client really did call it, and this
    // pane is about what this client did rather than a ranking the app could
    // top.
    let traffic = CallStats.shared.traffic(
      forClient: client.id, window: range.window, includeBuiltin: true)
    Card(title: "Calls") {
      VStack(alignment: .leading, spacing: 10) {
        if traffic.calls == 0 {
          Text("\(client.displayName) has not called anything in \(range.phrase).")
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          MetricRow {
            Tally(value: "\(traffic.calls)", label: "calls")
            Tally(value: "\(traffic.failures)", label: "failed")
            Tally(value: "\(traffic.profilesCalled)", label: "profiles")
            if let median = traffic.latency.p50 {
              Tally(
                value: CallStatsRollup.duration(milliseconds: median), label: "median")
            }
          }
          let heaviest = traffic.byServer.map(\.calls).max() ?? 0
          ForEach(traffic.byServer.prefix(4)) { row in
            RankedBar(
              label: row.id,
              fraction: heaviest > 0 ? Double(row.calls) / Double(heaviest) : 0,
              value: "\(row.calls)",
              caption: "about \(ToolCost.short(ToolCost.tokens(bytes: row.responseBytes))) "
                + "tokens of results",
              tint: row.failures > 0 ? StatTint.warn : StatTint.primary,
              help: row.failures > 0 ? "\(row.failures) failed" : nil)
          }
        }
      }
    }
  }

  private func othersCard(_ snapshot: Snapshot) -> some View {
    // What Configure would write, so a foreign entry is only flagged as
    // colliding with a key something is actually going to claim.
    let wanted = Set(ClientWiring.keys(for: writable).values)
    let count = snapshot.others.count

    return Card(title: "Other servers in this file (\(count))") {
      VStack(alignment: .leading, spacing: 10) {
        Text(
          "\(client.displayName) starts \(count == 1 ? "this one" : "these") itself. "
            + "\(count == 1 ? "It carries" : "They carry") no Bastion token and no write gate, "
            + "and nothing \(count == 1 ? "it does" : "they do") reaches the activity log. "
            + "Remove one once the same server is running through Bastion."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        ForEach(snapshot.others, id: \.key) { entry in
          Divider()
          foreignRow(entry, folder: nil, colliding: wanted.contains(entry.key))
        }
      }
    }
  }

  /// The same question asked of Claude Code's per-folder blocks.
  ///
  /// Its own card rather than more rows in the one above, because these are a
  /// different scope with a different remedy: a project server is wired for one
  /// folder and invisible everywhere else, which is exactly why they accumulate.
  /// Scrolling, and filterable, because there can be a hundred folders.
  private func workspacesCard(_ snapshot: Snapshot) -> some View {
    let written = snapshot.scoped.reduce(0) { $0 + $1.rows.filter { $0.state == .matches }.count }
    let total = snapshot.scoped.reduce(0) { $0 + $1.rows.count }
    return Card(title: "Workspaces (\(written) of \(total) written)") {
      VStack(alignment: .leading, spacing: 10) {
        Text(workspacesCaption)
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(snapshot.scoped, id: \.folder) { group in
              VStack(alignment: .leading, spacing: 4) {
                Text(abbreviate(group.folder))
                  .font(.caption).bold().foregroundStyle(.secondary)
                  .lineLimit(1).truncationMode(.head)
                  .textSelection(.enabled)
                if let note = group.note {
                  Text(note)
                    .font(.caption2).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(group.rows, id: \.key) { row in
                  HStack {
                    Text(row.key).font(.callout.monospaced())
                    Spacer()
                    Text(row.state == .matches ? "written" : "not written")
                      .font(.caption)
                      .foregroundStyle(row.state == .matches ? Color.secondary : Color.orange)
                  }
                }
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 240)
        if let first = WorkspaceStore.shared.workspaces.first {
          Button("Show Workspaces") { MainWindowController.show(.workspace(first.name)) }
            .controlSize(.small)
        }
      }
    }
  }

  private var workspacesCaption: String {
    switch client.projectFiles {
    case nil:
      return "Profiles in a workspace are written only into these folders, and apply in every "
        + "subfolder and worktree of a repository. They are left out of the list above."
    case let layout?:
      let token =
        layout == .grok
        ? "names the token file in Bastion's folder"
        : "starts bastion-bridge, which reads the token from Bastion's folder"
      return "Profiles in a workspace are written into \(layout.relativePath) in each of these "
        + "folders and its worktrees, and apply in every subfolder. Each entry \(token), so "
        + "no token is written into the folder, and the repository's .git/info/exclude keeps "
        + "the file out of git. They are left out of the list above."
    }
  }

  /// Claude Desktop's chat and claude.ai read skills from the account, not from
  /// any folder on this Mac, and claude.ai has no upload API Bastion could
  /// call. So the card is read-only: it lists what the account has synced down
  /// into Claude Code's folder, and hands over a ZIP for anything missing.
  private var accountSkillsCard: some View {
    let store = SkillStore.shared
    let synced = store.accountSkills
    let missing = store.catalog.filter { $0.isValid && !synced.contains($0.name) }
    return Card(title: "Account skills (\(synced.count))") {
      VStack(alignment: .leading, spacing: 10) {
        Text(
          "Claude Desktop's chat uses the skills on your Claude account, which you upload at "
            + "claude.ai under Customize, Skills. Bastion cannot link into it. These are the "
            + "account skills Claude Code has synced to this Mac."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        if synced.isEmpty {
          Text("None synced yet.").font(.caption).foregroundStyle(.secondary)
        } else {
          Text(synced.sorted().joined(separator: ", ")).font(.callout.monospaced())
            .textSelection(.enabled)
        }
        if !missing.isEmpty {
          Text("Not on your account yet:").font(.caption).bold()
          ForEach(missing) { skill in
            HStack {
              Text(skill.id).font(.callout.monospaced())
              Spacer()
              Button("Export ZIP…") { export(skill) }.controlSize(.small)
            }
          }
        }
      }
    }
  }

  private func export(_ skill: Skill) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "\(skill.name).zip"
    panel.allowedContentTypes = [.zip]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try SkillStore.shared.exportZIP(skill, to: url)
      result = "Exported \(skill.name) to \(url.path). Upload it at claude.ai, Customize, Skills."
    } catch {
      result = "Could not export \(skill.name): \(error.localizedDescription)"
    }
  }

  private func projectsCard(_ snapshot: Snapshot) -> some View {
    let folders = snapshot.projects.count
    let servers = snapshot.projects.reduce(0) { $0 + $1.entries.count }
    let shown = filtered(snapshot.projects)

    return Card(
      title: "Project servers (\(servers) across \(folders) folder\(folders == 1 ? "" : "s"))"
    ) {
      VStack(alignment: .leading, spacing: 10) {
        Text(
          "\(client.displayName) also keeps servers per project folder. These go around Bastion "
            + "the same way, and only apply inside the folder they are filed under."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        // Only once there are enough folders for scrolling to be worse than
        // typing. Below that the field is a control with nothing to do.
        if folders > 6 {
          TextField("Filter by folder or server", text: $projectFilter)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
        }

        if shown.isEmpty {
          Text("No folder matches '\(projectFilter)'.")
            .font(.caption).foregroundStyle(.secondary)
        } else {
          // A nested scroller, with a ceiling. Ninety-eight folders inline
          // would push the rest of the pane — including the result line these
          // buttons write to — permanently off the bottom of the window.
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              ForEach(shown, id: \.folder) { group in
                VStack(alignment: .leading, spacing: 6) {
                  Text(abbreviate(group.folder))
                    .font(.caption).bold()
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
                    .textSelection(.enabled)
                  ForEach(group.entries, id: \.key) { entry in
                    foreignRow(entry, folder: group.folder, colliding: false)
                  }
                }
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 240)
        }
      }
    }
  }

  private func filtered(
    _ groups: [(folder: String, entries: [ClientWiringMerge.ForeignEntry])]
  ) -> [(folder: String, entries: [ClientWiringMerge.ForeignEntry])] {
    let needle = projectFilter.trimmingCharacters(in: .whitespaces)
    guard !needle.isEmpty else { return groups }
    return groups.filter { group in
      group.folder.localizedCaseInsensitiveContains(needle)
        || group.entries.contains { $0.key.localizedCaseInsensitiveContains(needle) }
    }
  }

  private func foreignRow(
    _ entry: ClientWiringMerge.ForeignEntry,
    folder: String?,
    colliding: Bool
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(entry.key)
          .font(.system(.caption, design: .monospaced)).bold()
          .textSelection(.enabled)
        // Truncated in the middle: an `npx` line's useful half is the package
        // at the end, and a URL's is the host at the start.
        Text(entry.identity ?? "no command or url in this entry")
          .font(.system(.caption2, design: .monospaced))
          .foregroundStyle(.secondary)
          .lineLimit(2).truncationMode(.middle)
          .textSelection(.enabled)
        if colliding {
          Text("This is the entry standing in the way of Bastion's own '\(entry.key)'.")
            .font(.caption2).foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 8)
      Button("Remove…") { pending = Removal(key: entry.key, folder: folder) }
        .controlSize(.small)
    }
  }

  /// `/Users/olivier/Projects/…` as `~/Projects/…`. These paths are long enough
  /// that the home prefix is the least useful part of every one of them.
  private func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }

  // MARK: - Actions

  private func wire(force: Bool = false) {
    do {
      let profiles = writable
      let backup = try ClientWiring.wire(client, profiles: profiles, force: force)
      collision = []
      result =
        (profiles.isEmpty
          ? "Took out the entries that cannot be used from \(client.configURL.path)."
          : "Wrote \(profiles.count) entr\(profiles.count == 1 ? "y" : "ies") to \(client.configURL.path).")
        + (backup.map { " Previous version saved as \($0.lastPathComponent)." } ?? "")
        + " Restart \(client.displayName) to pick them up."
    } catch ClientWiring.WireError.collision(let name, let keys) {
      // The refusal is the feature. It also lands in `result`, so the reason
      // survives after the alert is dismissed.
      result = ClientWiring.WireError.collision(client: name, keys: keys).localizedDescription
      collision = keys
    } catch {
      result = "Could not write \(client.configURL.path): \(error.localizedDescription)"
    }
  }

  /// Deliberately without a confirmation, unlike the per-entry Remove above.
  /// That one takes out a server somebody configured by hand; this takes out
  /// entries Bastion wrote and nothing can use, and the pane has already listed
  /// every one of them by name. A backup is written either way.
  private func removeStale(_ count: Int) {
    do {
      let backup = try ClientWiring.removeStaleEntries(client, serving: ClientWiring.serving)
      result =
        "Removed \(count) stale entr\(count == 1 ? "y" : "ies") from \(client.configURL.path)."
        + (backup.map { " Previous version saved as \($0.lastPathComponent)." } ?? "")
    } catch {
      result = "Could not write \(client.configURL.path): \(error.localizedDescription)"
    }
  }

  private func unwire() {
    do {
      let backup = try ClientWiring.unwire(client)
      result =
        "Removed Bastion's entries from \(client.configURL.path)."
        + (backup.map { " Previous version saved as \($0.lastPathComponent)." } ?? "")
    } catch {
      result = "Could not write \(client.configURL.path): \(error.localizedDescription)"
    }
  }

  private func remove(_ removal: Removal) {
    do {
      let backup = try ClientWiring.removeEntry(
        removal.key, from: client, inProject: removal.folder)
      let scope: String = removal.folder.map { " in \(abbreviate($0))" } ?? ""
      result =
        "Removed '\(removal.key)'\(scope) from \(client.configURL.path)."
        + (backup.map { " Previous version saved as \($0.lastPathComponent)." } ?? "")
        + " Restart \(client.displayName) to pick it up."
    } catch {
      result = "Could not write \(client.configURL.path): \(error.localizedDescription)"
    }
    pending = nil
  }
}

/// The status colour, shared with the sidebar dot.
///
/// Declared here rather than on `ClientWiring` itself so that file keeps its
/// split: it is policy — paths, keys, transports — and imports no SwiftUI.
extension ClientWiring {
  static func tint(_ status: Status) -> Color {
    switch status {
    case .audited(.configured): .green
    case .audited(.notConfigured), .notInstalled: .secondary
    case .audited(.incomplete): .orange
    case .audited(.stale), .audited(.collides), .unreadable: .red
    }
  }
}

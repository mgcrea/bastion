import Foundation
import os

/// The servers this install actually runs.
///
/// `ServerCatalog` is what Bastion *ships with*; this is what somebody *chose*.
/// Everything downstream — the gateway's 404, the supervisor's spawn, the
/// profile store's validation — resolves through here and never through the
/// catalog, which is the one line that keeps "a request cannot name a server
/// you did not install" true.
///
/// ## What is on disk
///
/// `servers.json`, beside `profiles.json`, and it holds one of two shapes per
/// row:
///
/// - a **catalog** row is an id and nothing else, re-resolved against
///   `ServerCatalog.byID` on every load. A definition copied at install time
///   would freeze the day it was installed: a new variable the server started
///   reading, a dialect that finally flipped, a corrected description — none of
///   it would ever reach an install that already existed, and the app would
///   quietly run a year-old idea of what the server needs.
/// - a **custom** row carries the whole definition, because nothing else
///   remembers it.
///
/// A catalog row whose id is gone from the catalog is dropped with a log line
/// rather than repaired. That is a downgrade or a hand-edit, and both are cases
/// where guessing at what was meant is worse than saying so.
///
/// ## What is not on disk
///
/// Whether a server is *installed*. That is a directory on disk, and
/// `ServerInstaller.state(of:)` reads it. A second copy of the same fact in
/// this file would be a copy that can be wrong — a bookkeeping row saying
/// "1.2.0" over a directory somebody deleted — and there is no version of that
/// which fails safely.
@MainActor
@Observable
final class ServerStore {
  static let shared = ServerStore()

  private(set) var servers: [BastionServer] = []
  /// Set when the file is there and would not decode. Saves refuse while it
  /// is, so the original is never written over with what little survived —
  /// see `StoreFile`.
  private(set) var unreadable: StoreFile.Unreadable?
  /// Catalog rows whose id this build does not ship: written by a newer
  /// build, or by an older one before the entry was retired. Out of the list,
  /// and kept in the file, as `ProfileStore` keeps a profile whose server is
  /// not installed. Dropped from the file, they would also read to sync as a
  /// removal, and every other Mac would remove the server with its profiles
  /// and their credentials.
  private var unresolved: [Stored] = []

  /// The same list, readable without a hop to the main actor.
  ///
  /// Exactly `ProfileStore`'s reason: the gateway resolves a server on the
  /// connection's own blocking thread, and reaching an `@Observable` array from
  /// there would put a main-thread round trip in the hot path of every single
  /// request — on the same main thread that is drawing the menu.
  ///
  /// Written only from `refreshSnapshot`, which every mutation ends with.
  private nonisolated static let snapshot = OSAllocatedUnfairLock<[String: BastionServer]>(
    initialState: [:])

  /// The gateway's and the supervisor's lookup. A miss is a 404, never a spawn.
  nonisolated static func lookup(_ id: String) -> BastionServer? {
    snapshot.withLock { $0[id] }
  }

  /// Every id that will actually answer, for `/health`.
  ///
  /// Enabled only. `/health` is what a client or a script asks to find out what
  /// is reachable, and listing a server that is switched off would make it the
  /// one endpoint the answer is wrong about.
  nonisolated static func installedIDs() -> [String] {
    snapshot.withLock { table in table.values.filter(\.isEnabled).map(\.id).sorted() }
  }

  private func refreshSnapshot() {
    let table = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
    Self.snapshot.withLock { $0 = table }
  }

  private var fileURL: URL { AppSupport.directory.appendingPathComponent("servers.json") }

  init() { load() }

  func contains(_ id: String) -> Bool { servers.contains { $0.id == id } }

  func server(id: String) -> BastionServer? { servers.first { $0.id == id } }

  /// Catalog entries not installed yet, in catalog order.
  var available: [BastionServer] {
    let installed = Set(servers.map(\.id))
    return ServerCatalog.all.filter { !installed.contains($0.id) }
  }

  // MARK: - Persistence

  /// One row. `definition` present means custom; absent means "look it up".
  ///
  /// `enabled` is optional so that a `servers.json` written before the switch
  /// existed decodes unchanged, with `nil` meaning on. A server nobody ever
  /// switched off is on, which is the only reading that cannot surprise
  /// somebody on upgrade.
  private struct Stored: Codable {
    var id: String
    var definition: Definition?
    var enabled: Bool?
    // `lazyTools` was here until 1.32, a per-server override of loading tools
    // on demand. A file still carrying it decodes — the synthesized decoder
    // skips keys it does not know — and the key leaves on the next save.
  }

  /// A custom server, as typed. Deliberately not `Codable` on `BastionServer`
  /// itself: that would make every field of the runtime type part of the file
  /// format, including the ones only the catalog is allowed to set.
  struct Definition: Codable, Hashable {
    var displayName: String
    var summary: String
    /// The npm package, for a child entry. Optional so that a `servers.json`
    /// written before remote servers existed decodes unchanged — every row in
    /// one carries both, and a row carrying neither is a row this build wrote
    /// for a remote server.
    var npmName: String?
    var binName: String?
    /// The endpoint, for a remote entry. Its presence is what makes a row
    /// remote; `transport(for:)` reads exactly this.
    var url: String?
    var docsUrl: String?
    var dialect: String
    var writeGate: String?
    /// Remote only, and the counterpart to `writeGate`.
    var writeTools: [String]?
    var stateEnv: [String]
    var env: [Variable]
    /// Remote only: the server signs its users in with OAuth, and Bastion runs
    /// the flow. Optional and last, so a `servers.json` written before it
    /// existed decodes unchanged and every existing initialiser call compiles
    /// with it absent, which means "no".
    ///
    /// A switch and not a mode list, because the one claim a person adding a
    /// server by hand can make is "this server has a Sign in". Which subsets of
    /// the variables are enough on their own is still not theirs to state, so
    /// `make` derives the rest: every secret variable not marked required
    /// becomes the alternative to signing in, the way an API key is beside
    /// Linear's sign-in.
    var oauth: Bool?

    /// What this definition runs or reaches, as `ServerApprovals` compares it.
    var approvalValue: String {
      ServerApprovals.value(npmName: npmName, binName: binName, url: url)
    }

    struct Variable: Codable, Hashable {
      var name: String
      var required: Bool
      var secret: Bool
      var description: String
      /// Where the value lands on a remote request. Absent for a child, whose
      /// variables are environment variables.
      var header: Header?
      /// Present when the variable is a switch rather than free text. Optional
      /// so a file written before typed booleans existed decodes unchanged,
      /// with absent meaning "free text" — the additive rule `enabled` and
      /// `captureMode` already follow.
      var boolean: BooleanShape?

      struct Header: Codable, Hashable {
        var name: String
        var format: String
      }

      /// Named the same as the manifest's key, and carrying the same single
      /// field, so `servers.json` and a hand-edited custom row read alike.
      struct BooleanShape: Codable, Hashable {
        /// What the server does with the variable unset. See
        /// `BastionServer.EnvVar.booleanDefault` for why this is a default and
        /// not simply the value.
        var `default`: Bool
      }
    }

    /// A URL means remote; anything else is the child shape this file has
    /// always held.
    ///
    /// Falls back to a child with empty names rather than trapping: this
    /// decodes a file a user can hand-edit, and a malformed row should reach
    /// the "not installed" state where it can be seen and fixed, not crash the
    /// app on launch.
    var transport: BastionServer.Transport {
      // Any URL makes this a remote row, whatever its scheme. Judging the
      // scheme here would turn `http://…` into a package with an empty name,
      // and the refusal the user saw would be about npm rather than about the
      // URL they typed. `RemoteEndpoint` refuses it, with the right sentence,
      // at save time and again before every request.
      if let url, let endpoint = URL(string: url) {
        return .remote(endpoint: endpoint)
      }
      return .child(
        .init(
          npmName: npmName ?? "", binName: binName ?? "", distribution: .npm,
          localPath: "mcp-custom",
          vendor: .inferred(fromPackage: npmName ?? ""),
          // Never claimed for a custom entry. Provenance here is a checked
          // fact, verified against the registry by `make provenance-check`
          // before it is written into the manifest, and nothing has run that
          // check for a package the user typed in a minute ago. False means
          // "nothing to show", which is exactly true.
          provenance: false))
    }
  }

  func load() {
    // The fixture, and nothing off disk. `init()` calls this, so without the
    // branch a capture run would open the developer's own `servers.json` and
    // photograph whatever they happen to have installed.
    if DemoSeed.isEnabled {
      servers = DemoSeed.servers
      // Sorted like any other list. The fixture names its servers in the order
      // it finds readable, which is not an order the app can actually produce —
      // and a marketing plate showing a sidebar the shipped build would never
      // draw is worse than one that is merely arbitrary.
      sort()
      refreshSnapshot()
      return
    }
    let loaded = StoreFile.load([Stored].self, from: fileURL)
    if case .unreadable(let problem) = loaded {
      unreadable = problem
      hostLog("servers", .error, problem.localizedDescription)
    } else {
      unreadable = nil
    }
    guard case .decoded(let rows) = loaded else {
      // No file means an EMPTY LIST, and it means that even for an install
      // that already has profiles. "Ships with nothing installed" is the whole
      // ask, and the first version of this seeded the list from whatever the
      // existing profiles named — which was safe, and still wrong: it put three
      // servers in the sidebar that nobody had chosen in this app, each showing
      // "not installed", which is precisely the preloaded set the change was
      // supposed to remove.
      //
      // Nothing is lost by not doing it. `ProfileStore` sets aside a profile
      // whose server is not installed and keeps its row in `profiles.json`, and
      // installing that server hands the profile straight back. The setup is
      // waiting rather than adopted, which is a state the sidebar can show
      // honestly and an empty list cannot lie about.
      servers = [BuiltinServer.definition]
      refreshSnapshot()
      return
    }

    var seen = Set<String>()
    unresolved = []
    servers = rows.compactMap { row -> BastionServer? in
      guard !seen.contains(row.id) else {
        hostLog("servers", .error, "ignoring duplicate server '\(row.id)'")
        return nil
      }
      guard let resolved = Self.resolve(row) else {
        if row.definition == nil, Self.isValidID(row.id), row.id != BuiltinServer.id {
          unresolved.append(row)
          seen.insert(row.id)
        }
        return nil
      }
      seen.insert(row.id)
      return resolved
    }
    // Always present, however the file was written or hand-edited. It is the
    // one row that is part of the app rather than part of the user's list, so
    // its absence is never a choice somebody made — it is a file from before
    // the feature, or one somebody deleted a line out of.
    if !seen.contains(BuiltinServer.id) {
      servers.insert(BuiltinServer.definition, at: 0)
    }
    sort()
    refreshSnapshot()
  }

  private static func resolve(_ row: Stored) -> BastionServer? {
    guard isValidID(row.id) else {
      hostLog("servers", .error, "ignoring server with unusable id '\(row.id)'")
      return nil
    }
    // Before the catalog, and ignoring any `definition` the row carries: the
    // built-in server is defined by this build, and a file claiming otherwise
    // is a hand-edit that must not be able to redefine the control plane.
    if row.id == BuiltinServer.id {
      var builtin = BuiltinServer.definition
      builtin.isEnabled = row.enabled ?? false
      return builtin
    }
    guard let definition = row.definition else {
      guard let entry = ServerCatalog.byID[row.id] else {
        hostLog(
          "servers", .error,
          "ignoring '\(row.id)' — it is no longer in the catalog this build ships")
        return nil
      }
      var resolved = entry
      resolved.isEnabled = row.enabled ?? true
      return resolved
    }
    var resolved = make(id: row.id, from: definition)
    resolved.isEnabled = row.enabled ?? true
    return resolved
  }

  /// A stored custom definition becomes a runtime one.
  ///
  /// The fields a custom entry does **not** get to set are the point of this
  /// function existing rather than a decoding initialiser:
  ///
  /// - `distribution` is always `.npm`, because an npm package is the only
  ///   thing a custom entry can name. There is no field for a path and no field
  ///   for an argv, and that is what stops "add a server" from being "run this
  ///   command".
  /// - `gateBypass` is always empty. It is the mechanism for neutralising a
  ///   variable the *manifest* knows about; a user-supplied list of variables
  ///   to force to `"0"` would be a footgun with no upside.
  /// - `authModes` is empty unless the entry says it signs in with OAuth. A
  ///   mode set is a claim that some subsets of the variables are individually
  ///   sufficient, which nobody can state for a server they are adding by hand
  ///   — so a custom entry says what is required and stops there, and the only
  ///   claim it can add is `oauth`. `customAuthModes` says what that becomes.
  /// - `callbackEnv` is always empty, for the same reason: Bastion surfaces
  ///   those with a warning it cannot honestly attach to a variable it has not
  ///   seen.
  private static func make(id: String, from definition: Definition) -> BastionServer {
    BastionServer(
      id: id,
      displayName: definition.displayName,
      summary: definition.summary,
      transport: definition.url == nil
        ? .child(
          .init(
            npmName: definition.npmName ?? "", binName: definition.binName ?? "",
            distribution: .npm, localPath: "mcp-\(id)",
            vendor: .inferred(fromPackage: definition.npmName ?? ""),
            // See above: a custom entry has been through no check, so it makes
            // no claim.
            provenance: false))
        : definition.transport,
      docsURL: definition.docsUrl.flatMap(URL.init(string:)),
      dialect: BastionServer.Dialect(rawValue: definition.dialect) ?? .v2025_11_25,
      writeGate: definition.writeGate,
      writeTools: definition.writeTools ?? [],
      gateBypass: [],
      authModes: customAuthModes(definition),
      stateEnv: definition.stateEnv,
      callbackEnv: [],
      env: definition.env.map {
        .init(
          name: $0.name, isRequired: $0.required, isSecret: $0.secret, summary: $0.description,
          header: $0.header.map { .init(name: $0.name, format: $0.format) },
          booleanDefault: $0.boolean?.default)
      },
      origin: .custom)
  }

  /// See `BastionServer.AuthMode.custom`, which holds the rule apart from the
  /// store so `make unit` can assert it.
  static func customAuthModes(_ definition: Definition) -> [BastionServer.AuthMode] {
    BastionServer.AuthMode.custom(
      oauth: definition.oauth == true, isRemote: definition.url != nil,
      variables: definition.env.map {
        .init(name: $0.name, isRequired: $0.required, isSecret: $0.secret)
      })
  }

  private func save() throws {
    if let unreadable { throw unreadable }
    // Belt and braces. Nothing in a staged capture clicks the Enabled toggle,
    // but `setEnabled` is one stray keystroke away and a capture must not be
    // able to write the fixture over the developer's real list.
    if DemoSeed.isEnabled { return }
    refreshSnapshot()
    AppSupport.ensureDirectory()
    let rows =
      servers.map { server -> Stored in
        switch server.origin {
        // A built-in row carries nothing but its id and its switch. Writing a
        // definition would freeze this build's idea of it into the file.
        case .catalog, .builtin:
          Stored(id: server.id, definition: nil, enabled: server.isEnabled)
        case .custom:
          Stored(
            id: server.id, definition: Self.definition(of: server), enabled: server.isEnabled)
        }
      } + unresolved.filter { row in !servers.contains { $0.id == row.id } }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(rows).write(to: fileURL, options: .atomic)
    // 0o600 explicitly, and after every write: `.atomic` replaces the file, so
    // permissions set once do not survive the next save.
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    SyncHooks.didSave(.server)
  }

  private static func definition(of server: BastionServer) -> Definition {
    Definition(
      displayName: server.displayName,
      summary: server.summary,
      npmName: server.package?.npmName,
      binName: server.package?.binName,
      url: server.endpoint?.absoluteString,
      docsUrl: server.docsURL?.absoluteString,
      dialect: server.dialect.rawValue,
      writeGate: server.writeGate,
      writeTools: server.writeTools.isEmpty ? nil : server.writeTools,
      stateEnv: server.stateEnv,
      env: server.env.map {
        .init(
          name: $0.name, required: $0.isRequired, secret: $0.isSecret, description: $0.summary,
          header: $0.header.map { .init(name: $0.name, format: $0.format) },
          boolean: $0.booleanDefault.map { .init(default: $0) })
      },
      // Read back from the modes `customAuthModes` made, the only place a
      // custom entry's `.oauth` can come from. Absent rather than false when
      // off, so a row that never had it is written exactly as before.
      oauth: server.authModes.contains { $0.kind == .oauth } ? true : nil)
  }

  // MARK: - Editing

  enum StoreError: LocalizedError {
    case duplicateID(String)
    case unusableID(String)
    case unknownCatalogEntry(String)
    case unusablePackage(String)
    case unusableEndpoint(String)
    case unusableVariable(String)
    case unusableWriteGate(String)
    case oauthNeedsEndpoint
    case reservedVariable(String)
    case contradictoryVariable(name: String, detail: String)
    case renameWouldStrand(from: String, to: String, profiles: Int)
    case cannotRemoveBuiltin
    case reservedID(String)
    case notInList(String)
    case catalogOnlyCommand

    var errorDescription: String? {
      switch self {
      case .catalogOnlyCommand:
        return
          "A server that runs a command can only come from the catalog. Add a custom server "
          + "by npm package or by URL."
      case .duplicateID(let id):
        return "'\(id)' is already in your list"
      case .unusableID(let id):
        return "'\(id)' is not a usable name — lowercase letters, digits and dashes only"
      case .unknownCatalogEntry(let id):
        return "'\(id)' is not in the catalog"
      case .unusablePackage(let name):
        return "'\(name)' is not a usable npm package name"
      case .unusableEndpoint(let detail):
        return detail
      case .unusableVariable(let name):
        return "'\(name)' is not a usable environment variable name"
      case .unusableWriteGate(let gate):
        return
          "'\(gate)' is not one of this server's variables, so it would gate nothing — add it, "
          + "or leave the write gate out"
      case .reservedVariable(let name):
        return
          "\(name) is set by Bastion, or can change what code a server runs, so a custom server cannot declare it"
      case .contradictoryVariable(let name, let detail):
        return "'\(name)' \(detail)"
      case .oauthNeedsEndpoint:
        return
          "Sign in with OAuth is for a remote server. A package that signs itself in does it "
          + "through its own tools, and Bastion cannot run that flow for it"
      case .cannotRemoveBuiltin:
        return
          "Bastion's own server is part of the app and cannot be removed. Switch it off instead — "
          + "that stops it answering and keeps everything it owns."
      case .reservedID(let id):
        return "'\(id)' is reserved for Bastion's own server. Pick another name."
      case .notInList(let id):
        return "'\(id)' is not in your server list"
      case .renameWouldStrand(let from, let to, let profiles):
        return
          "'\(from)' has \(profiles) profile\(profiles == 1 ? "" : "s"). Renaming it to '\(to)' would "
          + "leave \(profiles == 1 ? "it" : "them") behind — the name is part of every profile's "
          + "identity, its endpoint and its Keychain entries. Remove the profile\(profiles == 1 ? "" : "s") "
          + "first, or keep the name."
      }
    }
  }

  /// Same rule as the manifest's, and for the same three reasons: this becomes
  /// a URL path segment, a directory name and a JSON key.
  nonisolated static func isValidID(_ id: String) -> Bool {
    !id.isEmpty && id.count <= 64
      && id.range(of: "^[a-z][a-z0-9-]*$", options: .regularExpression) != nil
  }

  /// npm's own rule, narrowed: no uppercase, no leading dot or underscore.
  nonisolated static func isValidPackage(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 214
      && name.range(
        of: "^(@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*$", options: .regularExpression) != nil
  }

  nonisolated static func isValidVariable(_ name: String) -> Bool {
    name.range(of: "^[A-Z][A-Z0-9_]*$", options: .regularExpression) != nil
  }

  /// Add a catalog entry to the list. Installing its code is a separate step,
  /// so that a failed download leaves a server you can retry rather than
  /// nothing at all.
  func install(catalogEntry id: String) throws {
    guard let entry = ServerCatalog.byID[id] else { throw StoreError.unknownCatalogEntry(id) }
    guard !contains(id) else { throw StoreError.duplicateID(id) }
    servers.append(entry)
    sort()
    try save()
    reclaimProfiles()
    hostLog("servers", .info, "added '\(id)' from the catalog")
  }

  /// Add or replace a custom entry.
  ///
  /// `original` is the id being edited, so that renaming is expressible without
  /// a delete-then-add that would strand the profiles in between.
  ///
  /// `arrivedFrom` names the Mac a synced definition came from. Such a save
  /// is recorded as waiting for a yes here before it is published, rather
  /// than as approved. See `ServerApprovals`.
  func upsert(
    custom id: String, definition: Definition, replacing original: String? = nil,
    arrivedFrom: String? = nil
  ) throws {
    guard Self.isValidID(id) else { throw StoreError.unusableID(id) }
    // Reserved, or a custom row would shadow the control plane on the next
    // load — `resolve` returns the built-in definition for this id whatever the
    // row says, so the entry the user typed would silently stop existing.
    guard id != BuiltinServer.id else { throw StoreError.reservedID(id) }
    // A custom entry supplies a PACKAGE or an ENDPOINT, and both are checked
    // here rather than at the point of use. `spawn(whatever_you_typed)` and
    // `fetch(whatever_you_typed)` are the same hole wearing two transports, and
    // the list is the one place either can be closed before anything reaches
    // the supervisor.
    if let url = definition.url, URL(string: url) == nil {
      throw StoreError.unusableEndpoint("'\(url)' is not a URL")
    }
    switch definition.transport {
    case .child(let package):
      guard Self.isValidPackage(package.npmName) else {
        throw StoreError.unusablePackage(package.npmName)
      }
    case .remote(let endpoint):
      // Shape only. Resolution happens at request time, where a name that
      // resolves somewhere else tomorrow is caught on the day it does — a
      // check here that passed once would be a check the user believes.
      do { try RemoteEndpoint.validateShape(endpoint) } catch {
        throw StoreError.unusableEndpoint(error.localizedDescription)
      }
    case .inProcess:
      throw StoreError.reservedID(id)
    case .system:
      // Unreachable from disk — a stored definition has a package or a URL
      // and no field for a command — and refused here anyway, because this is
      // the line that keeps it so. A custom command line is exactly
      // `spawn(whatever_you_typed)`.
      throw StoreError.catalogOnlyCommand
    }
    // No variables is a server with nothing to set: a public endpoint, a
    // package that reads no configuration, or one that signs in with OAuth.
    // This used to be refused, from before remote servers existed, and it
    // forced a placeholder variable onto exactly the servers that need none.
    if definition.oauth == true, definition.url == nil { throw StoreError.oauthNeedsEndpoint }
    for variable in definition.env where !Self.isValidVariable(variable.name) {
      throw StoreError.unusableVariable(variable.name)
    }
    // The same `spawn(whatever_you_typed)` hole as the package check above,
    // reached through the environment instead: a definition that may list
    // `NODE_OPTIONS` or `PATH` chooses what runs without naming a package.
    // The write gate counts, because Bastion writes it into the environment
    // last. A child only: a remote server's variables are headers, and the
    // name `ServerHandoff` derives for an app id starting `node-` is fine
    // there. `ReservedEnv` says which names and why.
    if case .child = definition.transport,
      let reserved = ReservedEnv.firstReserved(
        in: definition.env.map(\.name) + [definition.writeGate].compactMap { $0 })
    {
      throw StoreError.reservedVariable(reserved)
    }
    // A gate the server never reads gates nothing, and would read as off in
    // every UI while the server did whatever it liked. The editor checks this
    // before saving; here it holds for `add_custom_server` and sync too.
    if let gate = definition.writeGate, !definition.env.contains(where: { $0.name == gate }) {
      throw StoreError.unusableWriteGate(gate)
    }
    // The three combinations a switch cannot be in. The editor clears these as
    // they are typed, so reaching here means a hand-edited file in Application
    // Support — where a contradiction would not crash anything, it would just
    // quietly render the wrong control: a boolean also marked secret is drawn
    // as a SecureField, so the switch never appears and its value goes into the
    // Keychain where the editor cannot read it back to show which way it is
    // set. Same rules the manifest generator applies, for the same reasons.
    for variable in definition.env where variable.boolean != nil {
      if variable.secret {
        throw StoreError.contradictoryVariable(
          name: variable.name, detail: "is a switch, so it cannot also be a secret")
      }
      if variable.required {
        throw StoreError.contradictoryVariable(
          name: variable.name,
          detail: "is a switch, so it always has an answer and cannot be required")
      }
      if variable.header != nil {
        throw StoreError.contradictoryVariable(
          name: variable.name, detail: "is a switch, and a header carries a credential")
      }
      if variable.name == definition.writeGate {
        throw StoreError.contradictoryVariable(
          name: variable.name, detail: "is the write gate, which is set from each profile's toggle")
      }
    }

    // A remote variable with no sink is collected, stored in the Keychain and
    // then never sent. The generator refuses that in the manifest; this is the
    // same rule for an entry somebody typed.
    if definition.url != nil {
      for variable in definition.env where variable.header == nil {
        throw StoreError.unusableEndpoint(
          "\(variable.name) has no header, so nothing would ever send it")
      }
    }
    if id != original, contains(id) { throw StoreError.duplicateID(id) }

    // A rename is a new identity, not a new label. `name/server` is the profile
    // id, the URL path, the state directory and the Keychain account prefix, so
    // carrying profiles across one means rewriting all four — and getting it
    // half right means a credential left in the Keychain under a name nothing
    // will ever look up again. Refused rather than attempted, with the count,
    // because silently stranding them is the outcome nobody would notice until
    // a client stopped working.
    if let original, id != original {
      let stranded = ProfileStore.shared.profiles.filter { $0.serverID == original }.count
      guard stranded == 0 else {
        throw StoreError.renameWouldStrand(from: original, to: id, profiles: stranded)
      }
    }

    // Before the save, which is what lets the supervisor find the server.
    if let arrivedFrom {
      try ServerApprovalStore.shared.arrived(
        id, value: definition.approvalValue, from: arrivedFrom)
    }
    let made = Self.make(id: id, from: definition)
    var edited: String?
    if let original, let index = servers.firstIndex(where: { $0.id == original }) {
      servers[index] = made.carryingSwitches(from: servers[index])
      edited = original
      // The old id's install is now unreachable — nothing resolves through it —
      // so it goes with the name rather than sitting in Application Support as
      // a directory no code can name.
      if id != original {
        ServerInstaller.removeInstall(id: original)
        // The app to open is this server's, so it follows the name, and a
        // server added later under the old one does not inherit it.
        if let app = AppLaunchSettings.bundleID(for: original) {
          AppLaunchSettings.set(app, for: id)
          AppLaunchSettings.set(nil, for: original)
        }
      }
    } else {
      servers.append(made)
    }
    sort()
    try save()
    // Saved here, so allowed here: only an arrival from another Mac waits for
    // a click. See `ServerApprovals`. A refusal to record it is logged rather
    // than thrown, because the save above has already happened and a server
    // that is not marked as waiting runs.
    do {
      if arrivedFrom == nil {
        if let original, original != id { try ServerApprovalStore.shared.forget(original) }
        try ServerApprovalStore.shared.approve(id, value: definition.approvalValue)
      }
    } catch {
      hostLog(
        "servers", .error, "could not record '\(id)' as allowed: \(error.localizedDescription)")
    }
    // A running child or remote session holds the definition it was started
    // from: its command line, or its URL, headers and `writeTools`. Left
    // running, an edit would not reach it until a relaunch, so a tool newly
    // listed as a write stayed callable with writes off. Stopped
    // unconditionally, as `ServerInstaller` does after an install: a stop with
    // nothing running is a no-op, and the next call pays one spawn. A rename
    // has no profiles to stop, because one that would strand them is refused
    // above.
    if let edited {
      for profile in ProfileStore.shared.profiles where profile.serverID == edited {
        Supervisor.shared.stop(profile: profile.name, server: edited)
      }
    }
    reclaimProfiles()
    hostLog("servers", .info, "saved custom server '\(id)'")
  }

  /// Remove a server, its profiles, its credentials and its installed code.
  ///
  /// All four together, and that is deliberate. Left behind, the profiles would
  /// not stay usable: `ProfileStore.load` sets a profile whose server is gone
  /// aside as orphaned, out of every list, with its row kept in
  /// `profiles.json` and its credentials kept in the Keychain until a server of
  /// that id comes back. That is right for a server that is merely not
  /// installed yet, and wrong for one somebody removed on purpose: a removal
  /// that quietly keeps credentials for servers you removed months ago is the
  /// worst version of this, so it happens here, at once, with the Keychain
  /// sweep `ProfileStore.remove` does, behind a confirmation that says so.
  func remove(_ server: BastionServer) throws {
    guard server.origin != .builtin else { throw StoreError.cannotRemoveBuiltin }
    for profile in ProfileStore.shared.profiles where profile.serverID == server.id {
      Supervisor.shared.stop(profile: profile.name, server: server.id)
      try? ProfileStore.shared.remove(profile)
    }
    ServerInstaller.removeInstall(id: server.id)
    servers.removeAll { $0.id == server.id }
    try save()
    try? ServerApprovalStore.shared.forget(server.id)
    // A server added later under the same id is somebody else's choice to
    // make, not this one's to inherit.
    AppLaunchSettings.set(nil, for: server.id)
    hostLog("servers", .info, "removed '\(server.id)' and everything it owned")
  }

  /// Stop a server answering without destroying anything it owns.
  ///
  /// The middle setting the app was missing. Removing a server takes its
  /// profiles, their Keychain entries and its downloaded code with it, which is
  /// far too much to mean "not right now" — so that was the only way to say it,
  /// and nobody says it that way twice.
  ///
  /// The running children go, because a server that reports itself off while a
  /// process of it is still serving requests is a state nobody could reason
  /// about. Everything on disk stays: this is reversible by design, and
  /// `remove` is still how to mean "never again".
  ///
  /// Client configs are deliberately left alone. Rewriting somebody's
  /// `.claude.json` on a toggle is a much larger action than the toggle looks,
  /// and a disabled server's entry failing with Bastion's own sentence is a
  /// better outcome than an entry that silently vanished.
  ///
  /// Left alone is not the same as maintained, though, and it took a bug report
  /// to tell the two apart: while an existing entry stays, nothing writes a new
  /// one. `ProfileStore.onEnabledServers` is what Configure and `wire_client`
  /// write from, so switching a server off and then wiring a client for a
  /// different one no longer puts this one back.
  func setEnabled(_ enabled: Bool, for id: String) throws {
    guard let index = servers.firstIndex(where: { $0.id == id }) else {
      throw StoreError.notInList(id)
    }
    guard servers[index].isEnabled != enabled else { return }
    servers[index].isEnabled = enabled
    if !enabled {
      for profile in ProfileStore.shared.profiles where profile.serverID == id {
        Supervisor.shared.stop(profile: profile.name, server: id)
      }
    }
    try save()
    // Project blocks are written from the switched-on set, so they follow the
    // switch. The global block is additive and is not changed by a disable.
    ClientWiring.rewire()
    hostLog("servers", .info, "\(enabled ? "enabled" : "disabled") '\(id)'")
  }

  /// Re-read `profiles.json` so profiles waiting on a server just added come
  /// back with it.
  ///
  /// This is the other half of `ProfileStore`'s set-aside rule, and without it
  /// that rule only half works: the rows survive on disk and never return, so
  /// re-adding a server you removed last week looks like it lost your
  /// credentials — which are, in fact, still in the Keychain, waiting for a
  /// profile that is still in the file.
  ///
  /// A reload rather than a targeted move, because `ProfileStore` owns the
  /// partition and duplicating the rule here is how the two come to disagree.
  /// Safe because every mutation in that store saves immediately, so there is
  /// never unsaved state for a reload to discard.
  private func reclaimProfiles() {
    ProfileStore.shared.load()
  }

  /// Alphabetical by display name, with Bastion's own server pinned first.
  ///
  /// It used to follow `servers.json` order for catalog entries and go
  /// alphabetical only for custom ones. That order is the catalog's, not the
  /// user's: nothing in the app shows it, so a sidebar of five servers read as
  /// shuffled and a name had to be scanned for rather than jumped to.
  private func sort() {
    servers.sort { a, b in
      // Bastion itself first, always. It is the app rather than a choice, and a
      // control plane that moves around the list as servers are added and
      // removed is one nobody can find twice.
      if (a.origin == .builtin) != (b.origin == .builtin) { return a.origin == .builtin }
      switch a.displayName.localizedStandardCompare(b.displayName) {
      case .orderedAscending: return true
      case .orderedDescending: return false
      // Two servers may share a display name; the id cannot repeat, so it
      // keeps the order stable rather than leaving it to the sort.
      case .orderedSame: return a.id < b.id
      }
    }
  }

  // MARK: - Sync

  /// A server as it travels: its switch, and for a custom server its whole
  /// definition. A catalog row carries no definition, so the package and the
  /// endpoint always come from the catalog compiled into the receiving app.
  private struct Synced: Codable {
    var enabled: Bool?
    var definition: Definition?
  }
}

extension ServerStore: SyncedStore {
  /// Every custom server's current value, recorded as allowed here. When sync
  /// is switched on: what is already on this Mac was set up on this Mac.
  func approveCurrentCustomServers() {
    var current: [String: String] = [:]
    for server in servers where server.origin == .custom {
      current[server.id] = Self.definition(of: server).approvalValue
    }
    do {
      try ServerApprovalStore.shared.approveExisting(current)
    } catch {
      hostLog(
        "sync", .error,
        "could not record this Mac's servers as allowed: \(error.localizedDescription)")
    }
  }

  func syncFile(_ kind: ConfigSync.Kind) -> URL { fileURL }
  var syncUnreadable: Bool { unreadable != nil }
  func syncKnownFields(_ kind: ConfigSync.Kind) -> Set<String> { ["enabled", "definition"] }

  func syncEntities(_ kind: ConfigSync.Kind) -> [String: JSONValue] {
    var out: [String: JSONValue] = [:]
    for server in servers {
      let synced = Synced(
        enabled: server.isEnabled,
        definition: server.origin == .custom ? Self.definition(of: server) : nil)
      out[server.id] = try? JSONValue(encoding: synced)
    }
    // As they were, so they are neither a removal nor an edit made here.
    for row in unresolved where out[row.id] == nil {
      out[row.id] = try? JSONValue(encoding: Synced(enabled: row.enabled, definition: nil))
    }
    return out
  }

  func applySynced(_ kind: ConfigSync.Kind, _ envelopes: [ConfigSync.Envelope]) -> Set<String> {
    var held = Set<String>()
    for envelope in envelopes {
      do {
        try applySynced(envelope)
      } catch {
        held.insert(envelope.id)
        hostLog(
          "sync", .error,
          "kept server '\(envelope.id)' from \(envelope.from) aside: \(error.localizedDescription)")
      }
    }
    return held
  }

  private func applySynced(_ envelope: ConfigSync.Envelope) throws {
    let id = envelope.id
    guard let entity = envelope.entity, !envelope.deleted else {
      // The control plane exists on every Mac and is never removed by sync.
      guard id != BuiltinServer.id else { return }
      if let server = server(id: id) {
        try remove(server)
      } else if unresolved.contains(where: { $0.id == id }) {
        unresolved.removeAll { $0.id == id }
        try save()
      }
      return
    }
    let synced = try entity.decode(Synced.self)
    let enabled = synced.enabled ?? true
    if id == BuiltinServer.id {
      try setEnabled(enabled, for: id)
      return
    }
    if let definition = synced.definition {
      if server(id: id)?.origin == .catalog { throw StoreError.duplicateID(id) }
      // Through the same checks as a definition typed here, and waiting for
      // a yes on this Mac. A custom package is never installed by sync.
      if let problem = ServerApprovalStore.shared.problem {
        throw ServerApprovalStore.Unwritable(reason: problem)
      }
      try upsert(
        custom: id, definition: definition, replacing: contains(id) ? id : nil,
        arrivedFrom: envelope.from)
      try setEnabled(enabled, for: id)
      return
    }
    // A catalog row. An id this build does not ship is held, never dropped.
    guard ServerCatalog.byID[id] != nil else { throw StoreError.unknownCatalogEntry(id) }
    if let existing = server(id: id), existing.origin != .catalog {
      throw StoreError.duplicateID(id)
    }
    if !contains(id) { try install(catalogEntry: id) }
    try setEnabled(enabled, for: id)
    // Installed and started here, because the catalog chooses the code: the
    // package, its version range and its provenance are compiled into this
    // app, and nothing synced names any of them.
    if enabled, let server = server(id: id), server.package != nil,
      !ServerInstaller.isInstalled(server)
    {
      Task { await ServerInstaller.shared.install(server) }
    }
  }
}

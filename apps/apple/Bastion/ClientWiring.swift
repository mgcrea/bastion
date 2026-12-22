import AppKit
import Foundation
import MCPKitWiring

/// Bumped whenever Bastion writes a client config.
///
/// Every reader of a client's status goes to the file on every redraw and caches
/// nothing, which is right — the file belongs to another application. It leaves
/// one gap, though: nothing in SwiftUI's dependency graph changes when the file
/// does, so a view showing that status has no reason to redraw when Bastion
/// rewrites it. The detail pane got away with it by accident, because wiring
/// sets its `result` string; the sidebar dot had no such trigger and went on
/// showing the answer it computed at first render while the pane beside it
/// showed the new one.
///
/// A revision rather than the status itself. What is observable here is "the
/// file changed" — every reader still goes to the file for what it now says,
/// which is the property that makes a stale answer impossible rather than
/// merely unlikely.
///
/// It counts Bastion's own writes only. A config rewritten by the client that
/// owns it does not bump this, and the dot beside that client stays on its last
/// answer until something else redraws it — the same limit the sidebar has
/// always had, and the reason this is a revision to bump rather than a status
/// to store.
@MainActor
@Observable
final class ClientConfigRevision {
  static let shared = ClientConfigRevision()

  private(set) var value = 0

  func bump() { value += 1 }
}

/// Which MCP clients Bastion knows how to configure, and what to write into
/// each one.
///
/// Everything that touches the file itself lives in `ClientWiringMerge`, which
/// imports nothing but Foundation so `make wiring-check` can compile and
/// exercise it directly. This half is policy: paths, keys, transports.
///
/// Two facts shape the whole design. Clients disagree about where MCP servers
/// live — `mcpServers` here, `servers` there, nested under a folder in a third
/// — and they disagree about whether they can reach a URL at all. Claude
/// Desktop cannot, so it gets the bridge; everything else gets an HTTP entry
/// and no child process of its own.
@MainActor
enum ClientWiring {
  enum Transport {
    /// `type: http` with a loopback URL and a bearer header.
    case http
    /// The embedded bridge, spawned per server.
    case bridge
  }

  /// What the config file is written in.
  ///
  /// Only Codex is not JSON, and the difference is confined to opening and
  /// writing the file: `ClientWiringMerge` decides what an entry MEANS and does
  /// not read `type`, so a Codex entry flows through `isOurs`, `target`,
  /// `audit`, `collisions` and `merged` without any of them learning the file
  /// is TOML.
  enum Format {
    case json
    /// swift-mcp-kit's `WiringTOML`, which edits the `[mcp_servers]` blocks in place and
    /// leaves every other byte of somebody's hand-written file alone.
    case toml
  }

  struct Client: Identifiable {
    let id: String
    let displayName: String
    let configURL: URL
    /// Where servers live in that file. Not a constant across clients: Claude
    /// uses `mcpServers`, VS Code uses `servers`.
    let rootKey: String
    let transport: Transport
    /// A note about this client worth showing next to it.
    let caveat: String?
    let format: Format
    /// Where a TOML client takes request headers: Codex reads `http_headers`,
    /// Grok Build reads `headers` and drops `http_headers` as unrecognized.
    let tomlHeadersKey: String
    /// What LaunchServices is asked for this client's real icon, and the first
    /// evidence `isInstalled` takes.
    ///
    /// `nil` for the two clients that are a command rather than an app. Claude
    /// Code has no bundle at all; the ChatGPT & Codex row has one, because the
    /// ChatGPT app reads the same file the CLI does.
    let bundleID: String?
    /// The SF Symbol standing in where there is no app icon to draw: a CLI, an
    /// app that is not on this Mac, and every row under a capture. See
    /// `ClientIconView` for why the last of those is deliberate.
    let symbol: String

    /// The client this row is a profile of.
    ///
    /// Computed rather than stored, and that is not a shortcut. A stored field
    /// defaulting to `id` would put a line on every literal below and in
    /// `DemoSeed`, and would let a row exist whose family disagrees
    /// with its own id — a class of bug with no symptom. Derived from the id,
    /// it cannot drift, and it is the same answer `ToolFacade` reaches from the
    /// gateway's thread, where no `Client` exists to ask.
    var family: String { ClientIdentity.family(of: id) }

    /// Whether Bastion writes this client's per-folder project blocks inside
    /// its own config file. Claude Code's alone.
    var writesProjectBlocks: Bool { family == "claude-code" && format == .json }

    /// The file this client reads inside a folder, for the clients that keep
    /// project scope there rather than in a block of their own config: Codex,
    /// Grok Build and agy. See `ProjectFiles`.
    var projectFiles: ProjectFiles.Layout? { ProjectFiles.Layout.forFamily(family) }

    /// Whether workspace profiles reach this client at all.
    var hasProjectScope: Bool { writesProjectBlocks || projectFiles != nil }

    /// Spelled out rather than memberwise, so that adding a format did not put
    /// a line on every client that does not have one.
    init(
      id: String, displayName: String, configURL: URL, rootKey: String,
      transport: Transport, caveat: String?, format: Format = .json,
      tomlHeadersKey: String = "http_headers", bundleID: String? = nil, symbol: String
    ) {
      self.id = id
      self.displayName = displayName
      self.configURL = configURL
      self.rootKey = rootKey
      self.transport = transport
      self.caveat = caveat
      self.format = format
      self.tomlHeadersKey = tomlHeadersKey
      self.bundleID = bundleID
      self.symbol = symbol
    }

    /// A row from swift-mcp-kit's catalog, which holds each client's file, root key, format,
    /// bundle id and glyph. What a row adds is Bastion's: the caveat it shows, and the
    /// transport, which follows whether the client is known to take a URL with a header.
    init(_ wiring: WiringClient, displayName: String? = nil, caveat: String?) {
      self.init(
        id: wiring.id, displayName: displayName ?? wiring.displayName,
        configURL: wiring.configURL, rootKey: wiring.rootKey,
        transport: wiring.acceptsHTTP ? .http : .bridge, caveat: caveat,
        format: wiring.format == .toml ? .toml : .json, tomlHeadersKey: wiring.tomlHeadersKey,
        bundleID: wiring.bundleID, symbol: wiring.symbol)
    }

    /// Whether the client appears to be installed at all.
    ///
    /// The parent directory, not the config file: a client that has never been
    /// given an MCP server has no config yet, and "not installed" is a
    /// different and more discouraging answer than "not configured".
    var isInstalled: Bool {
      // Every fixture client is rooted at `/Users/you`, which exists on nobody's
      // Mac — so without this the client plate is the "not installed" empty
      // state on every run.
      if DemoSeed.isEnabled { return true }
      // LaunchServices first, which finds the app in `~/Applications`, on a
      // second volume, anywhere — the directory check below finds it in exactly
      // one place, and only once the client has written a config there. An
      // editor installed this morning and never given an MCP server reads as
      // "not installed" without this.
      if let bundleID,
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
      {
        return true
      }
      return FileManager.default.fileExists(atPath: configURL.deletingLastPathComponent().path)
    }
  }

  /// The discovered Claude Code profile rows, for at most `profileCacheTTL`.
  ///
  /// A cache in a file whose whole design is "read it again, cache nothing", so
  /// it needs its reason stated. That rule is about the CONTENTS of a config
  /// file, which belongs to another application and can change under Bastion at
  /// any moment. This caches which config FILES exist, which changes when
  /// somebody creates a config directory and at no other time.
  ///
  /// Required rather than tidy. `all` is read per sidebar redraw, per detail
  /// route — and, the one that decides it, once per row per redraw from
  /// `StatsPane`'s display-name lookup. An unguarded `readdir` of a home
  /// directory on that path is not something to ship. Same shape as
  /// `GatewayToken.issued()`, and for the same reason.
  private static var profileCache: (rows: [ClaudeProfiles.Row], at: Date)?
  private static let profileCacheTTL: TimeInterval = 5

  /// Drop the cache now. Settings calls this on every mutation, so a directory
  /// added by hand appears in the sidebar before the next redraw rather than
  /// within five seconds of it.
  static func forgetDiscoveredProfiles() {
    profileCache = nil
    ClientConfigRevision.shared.bump()
  }

  /// Also read by `SkillStore`, whose Claude Code targets are these folders.
  static var discoveredProfiles: [ClaudeProfiles.Row] {
    if let cached = profileCache, Date().timeIntervalSince(cached.at) < profileCacheTTL {
      return cached.rows
    }
    let rows = ClaudeProfiles.discovered()
    profileCache = (rows, Date())
    return rows
  }

  static var all: [Client] {
    // Before the scan, deliberately. Under a capture the fixture IS the list,
    // so discovery never runs and no golden screenshot can move with the
    // developer's home directory.
    if DemoSeed.isEnabled { return DemoSeed.clients }
    let home = FileManager.default.homeDirectoryForCurrentUser
    // Claude Code's other config directories, immediately after its default
    // row, so the sidebar groups them. Everything else about them is the
    // default row's — same file format, same root key, same transport — and the
    // only thing that varies is which file they point at.
    let profiles = discoveredProfiles.map { profile in
      Client(
        .claudeCode(
          configURL: profile.configURL, id: profile.id, displayName: profile.displayName),
        caveat:
          "a second Claude Code config directory — CLAUDE_CONFIG_DIR=\(profile.directory.path)")
    }
    return [
      // Outside `~/.claude`, and that is Claude Code's own layout rather than an oversight:
      // the default profile keeps its MCP config beside the folder, while every directory
      // named by `CLAUDE_CONFIG_DIR` holds its own. See `ClaudeProfiles.configName` — a recent
      // Claude Code also leaves a `~/.claude/.claude.json` holding first-run bookkeeping and no
      // servers, so this row never comes through discovery.
      Client(
        .claudeCode(configURL: WiringClient.claudeCodeConfigURL(directory: nil, home: home)),
        caveat: nil)
    ] + profiles + [
      // Every entry in this file is a `command`; it has no `type: http` among them. That is
      // the whole reason `bastion-bridge` exists.
      Client(
        .claudeDesktop(home: home),
        caveat: "spawns bastion-bridge, which starts Bastion on demand"),
      // `User/mcp.json`, never `User/settings.json`, which is JSONC: the kit's row says why.
      Client(.visualStudioCode(home: home), displayName: "VS Code", caveat: nil),
      Client(.cursor(home: home), caveat: nil),
      // The bridge, and not because LM Studio cannot take a URL: its own config may hold
      // remote servers, but as a bare `url` with no header anywhere in the file, so an entry
      // carrying a token is unverified there. An entry a client quietly ignores is worse than
      // one that spawns a process. Moves to `.http` once somebody has watched a header work.
      Client(
        .lmStudio(home: home),
        caveat: "spawns bastion-bridge; LM Studio's header shape is unverified"),
      // Same reasoning, less evidence: Windsurf's documented remote shape is a `serverUrl`,
      // which this does not write. stdio is the shape every MCP client agrees on.
      Client(
        .windsurf(home: home),
        caveat:
          "spawns bastion-bridge; Windsurf's remote shape is a serverUrl, which this does not write"
      ),
      // One client, not three: the ChatGPT desktop app, the Codex CLI and the Codex IDE
      // extension read this same file, so three rows would mean three tokens overwriting each
      // other's and an unwire of any one of them taking the other two out. It reaches a URL,
      // so no bridge: it runs on this machine, unlike Claude Desktop's connectors, which dial
      // from Anthropic's cloud and cannot see loopback at all.
      Client(
        .codex(home: home),
        caveat: "the ChatGPT app, the Codex CLI and the IDE extension all read this one file, "
          + "and the ChatGPT app rewrites it on launch"),
      // `agy mcp add` writes Windsurf's `serverUrl` + `headers` shape, but agy 1.5.18 reads
      // `type`/`url`/`headers` as well: a probe server saw the bearer header on `initialize`
      // and `tools/list` from both. So it gets `.http`, and its own `agy mcp disable` keeps
      // the entry's keys as written.
      Client(.antigravity(home: home), caveat: nil),
      // `headers`, not Codex's `http_headers`, which grok 1.0.92 drops as unrecognized. Grok
      // also reads `~/.claude.json`; an entry here outranks the one it would find there.
      Client(
        .grok(home: home),
        caveat: "also reads Claude Code's ~/.claude.json; an entry here takes precedence"),
    ]
  }

  // MARK: - What gets written

  /// The bridge inside this bundle.
  ///
  /// By path, so a config names the copy that wrote it. A bridge from a build
  /// directory and one from /Applications are different files and a config that
  /// pointed at the wrong one would start the wrong app.
  static var bridgePath: String {
    // Under a capture this would be the path inside the build directory the
    // shot was taken from — `apps/apple/.build/Build/Products/Release/…`, with
    // the developer's home in front of it. Claude Desktop's `reachLine` renders
    // it verbatim.
    if DemoSeed.isEnabled { return DemoSeed.bridgePath }
    return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/bastion-bridge").path
  }

  /// What every entry key starts with, and the reason it is a setting rather
  /// than the constant it used to be.
  ///
  /// It was `bastion-`, always. That is Bastion's opinion imposed on a file
  /// somebody else owns, and it is not free: the key becomes part of every tool
  /// name the model reads, so a `shopify` entry is `mcp__bastion_shopify__…` for
  /// as long as the config lives. Empty by default — the prefix is opt-in now,
  /// and the collision it was there to prevent is checked in `wire` rather than
  /// assumed away by a naming convention.
  nonisolated static let prefixKey = "clientKeyPrefix"

  nonisolated static var prefix: String {
    let stored = UserDefaults.standard.string(forKey: prefixKey) ?? ""
    return isValidPrefix(stored) ? stored : ""
  }

  /// Empty, or something that reads as the front of a key.
  ///
  /// A trailing dash is the ordinary case here rather than an edge one —
  /// `bastion-` is the whole point — so this is `Profile.isValidName` loosened
  /// by exactly that much, plus the empty string.
  nonisolated static func isValidPrefix(_ candidate: String) -> Bool {
    if candidate.isEmpty { return true }
    return candidate.count <= 32
      && candidate.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) != nil
  }

  /// The key a profile gets in a client config.
  ///
  /// Always `<prefix><profile>-<server>`, for every profile of every server.
  ///
  /// It used to be `<prefix><server>` while a server had one profile, and only
  /// grew the profile name once a second one appeared. That read better in a
  /// client's server list, and it was wrong: the shape of one profile's key
  /// depended on how many SIBLINGS it had, so adding a second profile renamed
  /// the first one's entry too. Nothing rewrote the configs already holding the
  /// old name, so the new profile stayed invisible to every client until
  /// somebody pressed Configure again — and the stale entry went on working,
  /// which is what made it look like the second profile had been ignored rather
  /// than like anything was broken.
  ///
  /// A key that depends only on the profile it names is also what makes
  /// `rewire` safe to run unattended: it can only keep a config current if the
  /// key it would write today is the key it wrote yesterday.
  static func keys(for profiles: [Profile]) -> [Profile: String] {
    let prefix = prefix
    // `bastion-` in front of Bastion's own server would be `bastion-bastion`,
    // which a client turns into tool names like
    // `mcp__bastion_bastion__list_servers`. The stutter is not cosmetic at that
    // point — it is in every tool name the model reads. Written as a rule about
    // the prefix rather than a check for the built-in id, so a `mcp-` prefix
    // still gives `mcp-bastion`.
    var stem = prefix
    while stem.hasSuffix("-") { stem.removeLast() }

    var out: [Profile: String] = [:]
    for profile in profiles {
      let body = "\(profile.name)-\(profile.serverID)"
      out[profile] = profile.serverID == stem ? body : prefix + body
    }
    return out
  }

  /// Project key → the scoped profiles written there and the key each one
  /// gets. Empty for a client whose project blocks Bastion does not write.
  ///
  /// Always computed from every profile that belongs in a client, whatever
  /// subset a caller of `wire` passed: the reconcile that consumes this removes
  /// what is not in it, so a partial answer would unwire the rest.
  static func projectEntries(for client: Client) -> [String: [Profile: String]] {
    guard client.hasProjectScope else { return [:] }
    // A profile this client gets globally is not written again per folder:
    // Claude Code would list it twice, once from each scope.
    let global = WorkspaceStore.shared.alsoGlobalIDs(for: client.id)
    var assigned = WorkspaceStore.shared.projectAssignments(
      for: ProfileStore.shared.forClients.filter { !global.contains($0.id) })
    // A file in a folder is not shared with the repository's worktrees the way
    // Claude Code's project block is, so each worktree gets its own.
    if client.projectFiles != nil {
      let fs = LocalWorkspaceFileSystem()
      for (key, profiles) in assigned {
        for worktree in ProjectFiles.worktrees(of: key, fs: fs) where assigned[worktree] == nil {
          assigned[worktree] = profiles
        }
      }
    }
    let keys = keys(for: Array(Set(assigned.values.flatMap { $0 })))
    return assigned.mapValues { profiles in
      Dictionary(
        profiles.compactMap { profile in keys[profile].map { (profile, $0) } },
        uniquingKeysWith: { first, _ in first })
    }
  }

  /// The two reasons Bastion declines to write a config.
  ///
  /// Both are about a file it does not own. Neither is recoverable by trying
  /// again, so both name what to change.
  enum WireError: LocalizedError {
    /// Keys the config already holds under entries Bastion did not write.
    case collision(client: String, keys: [String])
    /// Two profiles that reduce to one key, which would write one entry and
    /// silently drop the other.
    case ambiguousKeys([String])

    var errorDescription: String? {
      switch self {
      case .collision(let client, let keys):
        let names = keys.map { "'\($0)'" }.joined(separator: ", ")
        let one = keys.count == 1
        return
          "\(client)'s config already has \(one ? "an entry" : "entries") named \(names) that "
          + "Bastion did not write. Overwriting would replace \(one ? "a server" : "servers") "
          + "you configured yourself. Change the entry name prefix in Settings, or remove "
          + "\(one ? "it" : "them") from the config first."
      case .ambiguousKeys(let keys):
        return
          "Two profiles would be written under the same name: "
          + keys.map { "'\($0)'" }.joined(separator: ", ")
          + ". Rename a profile, or change the entry name prefix in Settings."
      }
    }
  }

  static func reach(for profile: Profile, transport: Transport) -> ClientWiringMerge.Reach {
    switch transport {
    case .http:
      return .http(
        url: "http://127.0.0.1:\(Gateway.shared.port)/s/\(profile.name)/\(profile.serverID)")
    case .bridge:
      return .bridge(
        command: bridgePath,
        args: ["--profile=\(profile.name)", "--server=\(profile.serverID)"])
    }
  }

  /// The entry itself, token included.
  ///
  /// The token goes in the config; the credential does not. That split is rule
  /// 5, and it is the reason writing a client config is defensible at all —
  /// what leaks if this file leaks is a revocable loopback token, not a
  /// brokerage refresh token.
  static func entry(
    for profile: Profile, transport: Transport, token: String, format: Format = .json,
    headersKey: String = "http_headers"
  ) -> [String: Any] {
    switch (reach(for: profile, transport: transport), format) {
    case (.http(let url), .json):
      return ["type": "http", "url": url, "headers": ["Authorization": "Bearer \(token)"]]
    // Codex has no `type`: a `url` is what makes an entry streamable HTTP. And
    // `http_headers` takes a literal, which is the fact that makes wiring it
    // possible at all -- its `bearer_token_env_var` names an environment
    // variable, and Bastion has no way to put one in Codex's environment.
    case (.http(let url), .toml):
      return ["url": url, headersKey: ["Authorization": "Bearer \(token)"]]
    // Unused today, and right anyway: Codex spells a stdio server with the same
    // three keys the JSON clients do.
    case (.bridge(let command, let args), _):
      return ["command": command, "args": args, "env": ["BASTION_TOKEN": token]]
    }
  }

  /// One token per client, minted once and reused.
  ///
  /// Reused rather than reminted, because minting replaces the Keychain item
  /// and every config already carrying the old token would stop working — so
  /// re-running "Configure" to pick up a new server would silently break the
  /// entries it was not touching.
  static func token(for client: Client) throws -> String {
    // Minted only when there is none. A token that is there and could not be
    // read — a locked keychain, a denied prompt — used to be replaced, and if
    // the config write then failed the Keychain held a new token while the
    // client still sent the old one, and every call came back 401.
    if let existing = try CredentialStore.lookup(.gatewayToken, account: client.id),
      !existing.isEmpty
    {
      return existing
    }
    return try GatewayToken.issue(to: client.id)
  }

  // MARK: - Opening the file

  /// Everything a reader needs from a client's config, whichever format it is
  /// in. The one place either format is opened.
  ///
  /// `servers` is the JSON-flavoured dictionary every function in
  /// `ClientWiringMerge` already takes, which is the point of the shape: the
  /// whole policy layer -- `isOurs`, `state`, `audit`, `collisions`,
  /// `foreignEntries` -- never learns that one of these files is TOML.
  nonisolated struct Config {
    let servers: [String: Any]
    /// The whole document, for the one question only Claude Code's file can
    /// answer. `nil` for TOML: Codex's project scope is a `.codex/config.toml`
    /// inside each repository rather than a block in this file, so there is
    /// nothing here to list and a project card that rendered would be lying.
    let root: [String: Any]?
    /// Names the client has switched off with `enabled = false`. Empty for
    /// JSON, which has no such key.
    let disabled: Set<String>
  }

  /// Whether the file itself is there.
  ///
  /// One place rather than a bare `fileExists` at each of the two call sites —
  /// `status` below and `ClientDetail.read()` — because both have to answer the
  /// same way under a capture, and a guard on one of them is a guard on
  /// neither.
  static func hasConfig(_ client: Client) -> Bool {
    if DemoSeed.isEnabled { return true }
    return FileManager.default.fileExists(atPath: client.configURL.path)
  }

  static func read(_ client: Client) throws -> Config {
    // The fixture, and never the developer's own file. This is the single worst
    // leak in the set: `ClientDetail` renders every foreign entry's argv — which
    // routinely holds a token — and one heading per project folder, which
    // routinely holds a client's name.
    if DemoSeed.isEnabled { return DemoSeed.config(for: client) }
    switch client.format {
    case .json:
      let root = try WiringFile.readJSON(client.configURL)
      return Config(
        servers: root[client.rootKey] as? [String: Any] ?? [:], root: root, disabled: [])
    case .toml:
      let document = try WiringTOML.read(client.configURL)
      return Config(servers: document.servers, root: nil, disabled: document.disabled)
    }
  }

  // MARK: - Status

  enum Status: Equatable {
    case notInstalled
    case unreadable(String)
    case audited(ClientWiringMerge.Audit)

    var summary: String {
      switch self {
      case .notInstalled: return "not installed"
      case .unreadable(let why): return "unreadable — \(why)"
      case .audited(.configured): return "configured"
      case .audited(.notConfigured): return "not configured"
      case .audited(.stale(let where_)): return "points elsewhere — \(where_)"
      case .audited(.incomplete(let missing)):
        // Capped, because this is a tooltip and a header line. A config on an
        // older key scheme audits as EVERY expected key missing — sixteen of
        // them on the machine this was written against — and a sentence that
        // long stops being read at all. The count is the fact; the names are
        // the sample. `ClientDetail`'s entries card lists them in full.
        return "missing \(Status.sample(missing))"
      case .audited(.collides(let keys)):
        return "\(keys.joined(separator: ", ")) already taken by another server"
      }
    }

    /// A few names and then a count, for a list that has no upper bound.
    ///
    /// Four because that is about what fits before a tooltip wraps, and the
    /// shape — names, then "and N more" — keeps the sentence true at every
    /// length rather than only at short ones.
    static func sample(_ names: [String], limit: Int = 4) -> String {
      guard names.count > limit else { return names.joined(separator: ", ") }
      let shown = names.prefix(limit).joined(separator: ", ")
      return "\(shown) and \(names.count - limit) more"
    }
  }

  static func status(of client: Client, profiles: [Profile]) -> Status {
    // Scoped profiles are not expected in the global block, so they must not be
    // counted missing there. Their folders are reported by the client pane.
    let profiles = WorkspaceStore.shared.globalOnly(profiles, for: client.id)
    guard client.isInstalled else { return .notInstalled }
    guard hasConfig(client) else { return .audited(.notConfigured) }
    let config: Config
    do {
      config = try read(client)
    } catch {
      return .unreadable(error.localizedDescription)
    }
    let servers = config.servers
    let keys = keys(for: profiles)
    let expected = profiles.compactMap {
      profile -> (key: String, reach: ClientWiringMerge.Reach, label: String)? in
      guard let key = keys[profile] else { return nil }
      return (key, reach(for: profile, transport: client.transport), profile.serverID)
    }
    return .audited(ClientWiringMerge.audit(servers: servers, expected: expected))
  }

  // MARK: - Writing

  /// Run a read-modify-write again if the file changed underneath it.
  ///
  /// Wrapping the whole operation and not just the write is what makes the
  /// retry correct rather than merely repeated: the second pass re-reads, and
  /// so re-runs the collision check against the entries that arrived in the
  /// window. A retry that only re-serialised the first pass's merge would write
  /// over exactly the entry it was supposed to notice.
  ///
  /// Twice, not until it succeeds: a file being rewritten faster than this can
  /// read it is not a race to keep entering, and every caller already has
  /// somewhere to put the sentence.
  static func retryingIfChanged<T>(_ url: URL, _ body: () throws -> T) throws -> T {
    let attempts = 2
    for attempt in 1...attempts {
      do { return try body() } catch WiringFile.WriteError.changedUnderneath(_)
        where attempt < attempts
      {
        continue
      }
    }
    throw WiringFile.WriteError.changedUnderneath(url)
  }

  /// `force` overwrites entries Bastion did not write. Off by default, and the
  /// caller has to say so twice — once in the UI, once here — because the thing
  /// being overwritten is a server somebody configured by hand.
  @discardableResult
  static func wire(
    _ client: Client,
    profiles: [Profile],
    retiring: Set<String> = [],
    force: Bool = false
  ) throws -> URL? {
    // A store that is there and would not decode reads as empty, and wiring
    // from an empty list takes every Bastion entry back out of the client's
    // file — scoped profiles land in the global block when it is the
    // workspaces. Refused, for the click and the unattended rewire alike, with
    // the sentence that says which file and where its copy is.
    if let problem = unreadableStore { throw problem }
    let backup = try retryingIfChanged(client.configURL) {
      try wireOnce(client, profiles: profiles, retiring: retiring, force: force)
    }
    // After the config, and outside its retry: these are other files, and a
    // folder that refuses is reported rather than failing the wire.
    if client.projectFiles != nil { writeProjectFiles(client) }
    return backup
  }

  /// The first of the stores wiring reads from that could not be read.
  static var unreadableStore: StoreFile.Unreadable? {
    ProfileStore.shared.unreadable ?? ServerStore.shared.unreadable
      ?? WorkspaceStore.shared.unreadable
  }

  private static func wireOnce(
    _ client: Client,
    profiles: [Profile],
    retiring: Set<String>,
    force: Bool
  ) throws -> URL? {
    // Scoped profiles leave the global block of every client, except the ones
    // a workspace also makes global in this one. Retiring every excluded id,
    // not only the ones passed in, is what removes an entry written before its
    // profile was scoped, or before this client was taken off its list.
    let scoped = WorkspaceStore.shared.excludedFromGlobal(for: client.id)
    // The same for a profile Bastion would refuse to serve: an entry for it
    // fails in every session, so it leaves the file until it can answer.
    let withheld = Set(ProfileStore.shared.withheldFromClients.keys.map(\.id))
    let profiles = profiles.filter { !scoped.contains($0.id) && !withheld.contains($0.id) }
    let retiring = retiring.union(scoped).union(withheld)
    let planned = projectEntries(for: client)
    let keys = keys(for: profiles)
    // Unreachable while the prefix was a constant; reachable the moment it is
    // typed by hand. Refusing beats writing one of the two entries and leaving
    // the other profile silently unwired.
    let duplicates = Dictionary(grouping: keys.values, by: { $0 }).filter { $0.value.count > 1 }
    guard duplicates.isEmpty else { throw WireError.ambiguousKeys(duplicates.keys.sorted()) }
    let projectDuplicates = ClientWiringMerge.ambiguousKeys(planned.mapValues { Array($0.values) })
    guard projectDuplicates.isEmpty else { throw WireError.ambiguousKeys(projectDuplicates) }

    // One read, whichever format. For TOML the whole document is kept and not
    // just its servers, because the splice quotes the original text back out of
    // it; `root` is the synthetic wrapper that lets the merge below be the same
    // merge every other client gets.
    //
    // The stamp is taken first, before either read, so it describes the bytes
    // this merge is computed from. Every write below is conditional on it.
    let stamp = WiringFile.stamp(of: client.configURL)
    let exists = stamp != .absent
    var document = WiringTOML.empty
    var root: [String: Any] = [:]
    switch client.format {
    case .toml:
      if exists { document = try WiringTOML.read(client.configURL) }
      root = [client.rootKey: document.servers]
    case .json:
      if exists { root = try WiringFile.readJSON(client.configURL) }
    }

    // Before the token, so a refusal does not leave a Keychain item behind for a
    // client that was never configured.
    if !force {
      let existing = root[client.rootKey] as? [String: Any] ?? [:]
      let taken = ClientWiringMerge.collisions(servers: existing, keys: Array(keys.values))
      guard taken.isEmpty else {
        throw WireError.collision(client: client.displayName, keys: taken)
      }
      if client.writesProjectBlocks {
        let projectTaken = ClientWiringMerge.projectCollisions(
          in: root, keys: planned.mapValues { Array($0.values) })
        guard projectTaken.isEmpty else {
          throw WireError.collision(client: client.displayName, keys: projectTaken)
        }
      }
    }

    let token = try token(for: client)
    var entries: [String: [String: Any]] = [:]
    for profile in profiles {
      guard let key = keys[profile] else { continue }
      entries[key] = entry(
        for: profile, transport: client.transport, token: token, format: client.format,
        headersKey: client.tomlHeadersKey)
    }

    var merged = ClientWiringMerge.merged(
      into: root, rootKey: client.rootKey, entries: entries, retiring: retiring)
    var projectCount = 0
    if client.writesProjectBlocks {
      let desired = planned.mapValues { byProfile in
        Dictionary(
          byProfile.map { profile, key in
            (
              key,
              entry(
                for: profile, transport: client.transport, token: token, format: client.format)
            )
          }, uniquingKeysWith: { first, _ in first })
      }
      projectCount = desired.values.reduce(0) { $0 + $1.count }
      merged = ClientWiringMerge.reconciledProjects(merged, desired: desired)
    }
    let backup: URL?
    switch client.format {
    case .toml:
      // Laid over our existing blocks, so the user's own keys survive the
      // re-render. See `ClientWiringMerge.carried`.
      backup = try splice(
        client, document, into: servers(merged, client.rootKey),
        upserting: try ClientWiringMerge.carried(document, upserting: entries),
        expecting: stamp)
    case .json:
      backup = try ClientWiringMerge.write(
        merged, to: client.configURL, backupSuffix: "bastion-backup", expecting: stamp)
    }
    // Not the per-folder files, which are written after this and may fail. The
    // ledger speaks for those that succeed.
    let withheldHere = client.hasProjectScope ? withheld : withheld.subtracting(scoped)
    if let isEmptied = ClientEligibility.remembers(
      entriesWritten: entries.count + projectCount, withheld: withheldHere.count)
    {
      rememberEmptied(client, isEmptied)
    }
    // Bastion has now written this file, so `rewire` may keep it current. A
    // no-op for every client with a single config file.
    ClaudeProfiles.adopt(client.id)
    ClientConfigRevision.shared.bump()
    hostLog(
      "wiring", .info,
      "\(client.displayName): wrote \(entries.count) entr\(entries.count == 1 ? "y" : "ies")"
        + (projectCount > 0
          ? " and \(projectCount) across \(planned.count) project folder"
            + (planned.count == 1 ? "" : "s") : "")
        + (backup.map { " (backup at \($0.lastPathComponent))" } ?? ""))
    return backup
  }

  /// Whether `rewire` will keep this client's config current by itself.
  ///
  /// True for every client with one config file. For a discovered Claude Code
  /// profile it is false until Configure has been pressed once — see `rewire`.
  static func isAdopted(_ client: Client) -> Bool {
    guard ClientIdentity.suffix(of: client.id) != nil else { return true }
    return ClaudeProfiles.adopted().contains(client.id)
  }

  /// Bring every client that already points at Bastion back in line with the
  /// profiles that exist now.
  ///
  /// The missing half of multi-profile support. `keys(for:)` decides what a
  /// profile is called in a config and `wire` writes it, but until this existed
  /// nothing connected either one to the moment the set of profiles CHANGED:
  /// `wire` ran from the Configure button and from `wire_client`, and nowhere
  /// else. Adding a profile updated Bastion and left every client holding the
  /// previous answer, with nothing on screen to say so — the entry already
  /// there still resolved, so the new profile simply never appeared.
  ///
  /// Silent by design. This runs from inside a profile save, and a client whose
  /// config is read-only, locked, or holding a colliding entry is not a reason
  /// to fail that save: the profile is Bastion's own state, the config is a
  /// copy of it. Every outcome lands in the log, and the Clients pane goes on
  /// reporting what each file actually holds.
  ///
  /// `retiring` carries the profiles that no longer exist, which `wire` cannot
  /// infer from the set it is writing. See `ClientWiringMerge.merged`.
  ///
  /// Gated on `autoWires`, which is the difference between this and Configure:
  /// one is somebody asking, and this one is not.
  static func rewire(retiring: Set<String> = []) {
    // New clones under a workspace's parent folder are found here, and the
    // skills reconcile below needs the same answer.
    WorkspaceStore.shared.rescan()
    // Before the gate, deliberately: `autoWires` is about MCP config files,
    // and skills are symlinks the user asked for in the Skills pane. With no
    // source configured this does nothing, and `SkillStore.reconciles` is its
    // own gate that keeps a Debug build from touching the real skills
    // folders it shares with the installed Release app.
    SkillStore.shared.reconcile()
    guard autoWires else { return }
    let profiles = ProfileStore.shared.forClients
    let adopted = ClaudeProfiles.adopted()
    for client in all where client.isInstalled {
      // A discovered profile row is not Bastion's to keep current until Bastion
      // has written it once.
      //
      // `isWired` is the wrong question for these, and only for these. It asks
      // whether the file holds an entry `isOurs` claims — loopback host, three
      // path segments — and a config populated by copying entries out of
      // another Claude profile's file passes that test without Bastion ever
      // having touched it. So the first launch after this shipped would rewrite
      // somebody's hand-made file unasked, which is exactly what `isWired`'s own
      // comment below says must not happen.
      //
      // Only profile rows are gated. The default `claude-code` row has no
      // suffix, so every config Bastion has been writing all along goes on
      // taking the path it always has.
      if ClientIdentity.suffix(of: client.id) != nil, !adopted.contains(client.id) { continue }
      guard isWired(client) else { continue }
      do {
        try wire(client, profiles: profiles, retiring: retiring)
      } catch {
        hostLog(
          "wiring", .error,
          "\(client.displayName): left unchanged — \(error.localizedDescription)")
      }
    }
    // After the wiring above, so a profile wired this pass is current before
    // its allowlist is. Same gate: a Debug build never gets here.
    refreshLockdowns()
  }

  private static var rewireScheduled = false

  /// `rewire`, once for a burst, after the change that asked for it is done.
  ///
  /// For whatever can change which profiles belong in a client. Saving one
  /// profile can write several secrets and its values, and a sync pass edits
  /// many.
  static func scheduleRewire() {
    guard !rewireScheduled else { return }
    rewireScheduled = true
    Task { @MainActor in
      rewireScheduled = false
      rewire()
      // The panes show what is left out, which can change with no file written.
      ClientConfigRevision.shared.bump()
    }
  }

  /// Whether this instance may rewrite other applications' configs unasked.
  ///
  /// Automatic rewiring is the one thing Bastion does to somebody else's file
  /// without being asked for it, and a Debug build is precisely the instance
  /// that must not: it keeps its own `profiles.json` under
  /// `io.mgcrea.bastion.debug` but shares every client config with the
  /// installed Release app. So a check script spawning this binary rewrites the
  /// real `~/.claude.json` from a profile set that is not the user's — which is
  /// how three `checkro-bastion` entries and a `prod-reddit` that matched no
  /// profile once ended up in it, from a `make builtin` run.
  ///
  /// Release on, Debug off, `-autoWireClients YES` to turn it back on for a
  /// developer exercising the path. Pressing _Configure_ is unaffected in
  /// either build: that one is somebody asking.
  nonisolated static var autoWires: Bool {
    // Not `as? Bool`: a launch argument arrives as the string "YES", which
    // that cast turns into nil. `bool(forKey:)` reads YES/NO/true/false/1/0.
    if UserDefaults.standard.object(forKey: "autoWireClients") != nil {
      return UserDefaults.standard.bool(forKey: "autoWireClients")
    }
    #if DEBUG
      return false
    #else
      return true
    #endif
  }

  /// Bring the configs written under the previous key scheme up to date.
  ///
  /// `keys(for:)` used to name a single-profile server after the server alone,
  /// so a config written before that changed holds `shopify` where this build
  /// writes `prod-shopify`. Nothing about those entries is broken — they
  /// resolve, and `isOurs` still claims them — but every key the current build
  /// looks for is missing under its new name, and `audit` reads a config with
  /// all of them missing as `.notConfigured`. Without this a correctly wired
  /// client would report as unconfigured, and go on serving the old keys, until
  /// somebody happened to press Configure. `merged` drops an entry of ours that
  /// reaches an endpoint being written under a different key, so one pass
  /// renames them in place rather than leaving two.
  ///
  /// Every launch rather than once behind a flag. A one-shot cannot finish the
  /// job: a client whose config was locked or colliding on the first launch
  /// would keep its old names permanently. Repeating is free because a write that changes
  /// nothing is refused in `ClientWiringMerge.write`.
  static func migrateKeyScheme() {
    rewire()
  }

  /// Whether a client's config already holds an entry Bastion wrote.
  ///
  /// The gate on `rewire`, and deliberately not `status(of:)`: that asks whether
  /// a config matches what `keys(for:)` would write TODAY, and the configs most
  /// in need of rewiring are precisely the ones written under a previous answer
  /// — every one of them audits as `.notConfigured`, because every expected key
  /// is missing under its new name. Asking `isOurs` instead survives a rename,
  /// which is the whole point of running this unattended.
  ///
  /// A client Bastion has never been configured into stays untouched. Wiring is
  /// somebody's decision, and this is not a way to make it for them.
  static func isWired(_ client: Client) -> Bool {
    // Before the config is read: a client whose own file has gone missing or
    // will not parse still has folders of Bastion's to keep current.
    if client.projectFiles != nil, !ProjectFileLedger.folders(client.id).isEmpty { return true }
    if isEmptied(client) { return true }
    guard hasConfig(client), let config = try? read(client) else { return false }
    if config.servers.values.contains(where: { ClientWiringMerge.isOurs($0) }) { return true }
    // A config whose every profile is scoped holds nothing of ours globally,
    // and still has to be kept current.
    return client.writesProjectBlocks
      && config.root.map(ClientWiringMerge.hasOurProjectEntries) == true
  }

  /// Clients whose last write left no entry of Bastion's, because every
  /// profile they get is switched off or signed out. Still wired, though the
  /// file cannot say so.
  private static let emptiedKey = "clientsWithEveryProfileWithheld"

  static func isEmptied(_ client: Client) -> Bool { emptied.contains(client.id) }

  private static var emptied: Set<String> {
    Set(UserDefaults.standard.stringArray(forKey: emptiedKey) ?? [])
  }

  private static func rememberEmptied(_ client: Client, _ isEmptied: Bool) {
    var ids = emptied
    guard isEmptied != ids.contains(client.id) else { return }
    if isEmptied { ids.insert(client.id) } else { ids.remove(client.id) }
    UserDefaults.standard.set(ids.sorted(), forKey: emptiedKey)
    ClientConfigRevision.shared.bump()
  }

  @discardableResult
  static func unwire(_ client: Client) throws -> URL? {
    // An allowlist naming a Bastion that is no longer wired would block every
    // server the profile has. A key edited by hand since is no longer ours to
    // remove: it is dropped from the record and left in place, and the keys
    // still in Bastion's shape are removed.
    if supportsLockdown(client), let recorded = ClientLockdown.recorded(client.id) {
      do {
        try setLockdown(client, on: false)
      } catch ClientLockdown.Refusal.drifted(let keys) {
        ClientLockdown.record(client.id, owned: recorded.subtracting(keys))
        try setLockdown(client, on: false)
        hostLog(
          "wiring", .info,
          "\(client.displayName): left \(keys.joined(separator: ", ")) in settings.json, "
            + "edited by hand since Bastion wrote it")
      }
    }
    let backup = try retryingIfChanged(client.configURL) { try unwireOnce(client) }
    rememberEmptied(client, false)
    if client.projectFiles != nil { clearProjectFiles(client) }
    return backup
  }

  private static func unwireOnce(_ client: Client) throws -> URL? {
    let stamp = WiringFile.stamp(of: client.configURL)
    guard stamp != .absent else { return nil }
    let backup: URL?
    switch client.format {
    case .toml:
      let document = try WiringTOML.read(client.configURL)
      let stripped = ClientWiringMerge.unmerged(
        from: [client.rootKey: document.servers], rootKey: client.rootKey)
      backup = try splice(
        client, document, into: servers(stripped, client.rootKey), expecting: stamp)
    case .json:
      let root = try WiringFile.readJSON(client.configURL)
      var stripped = ClientWiringMerge.unmerged(from: root, rootKey: client.rootKey)
      if client.writesProjectBlocks {
        stripped = ClientWiringMerge.reconciledProjects(stripped, desired: [:])
      }
      backup = try ClientWiringMerge.write(
        stripped, to: client.configURL, backupSuffix: "bastion-backup", expecting: stamp)
    }
    ClientConfigRevision.shared.bump()
    hostLog("wiring", .info, "\(client.displayName): removed Bastion's entries")
    return backup
  }

  /// Whether this instance's profiles are the ones these configs were written
  /// from.
  ///
  /// The same split `autoWires` is about, reached from the other side. A Debug
  /// build keeps its own `profiles.json` under `io.mgcrea.bastion.debug` and
  /// shares every client config with the installed Release app, so `serving`
  /// there describes a different machine's worth of profiles than the file it
  /// is about to be compared against. On the machine this was written on that
  /// is nine profiles against eighteen: `prod/reddit` exists only in the Debug
  /// set and `olouv/reddit` only in the real one, so the two instances disagree
  /// about which entries are dead in both directions at once.
  ///
  /// `autoWires` keeps that instance from acting on the disagreement unasked.
  /// This keeps it from asking somebody else to: a stale list computed from the
  /// wrong profile set is not a warning a person can act on, it is fifteen
  /// working entries with a Remove button under them.
  ///
  /// Release on, Debug off, `-trustProfilesForStaleEntries YES` for a developer
  /// exercising the path deliberately — pointing a Debug build at a config it
  /// really did write.
  nonisolated static var profilesAreAuthoritative: Bool {
    // Not `as? Bool`, for the reason `autoWires` gives: the launch argument
    // `-trustProfilesForStaleEntries YES` arrives as a string, and the cast
    // turned it into nil and the default.
    if UserDefaults.standard.object(forKey: "trustProfilesForStaleEntries") != nil {
      return UserDefaults.standard.bool(forKey: "trustProfilesForStaleEntries")
    }
    #if DEBUG
      return false
    #else
      return true
    #endif
  }

  /// Every `<profile>/<server>` Bastion currently serves.
  ///
  /// EVERY profile, deliberately, and not `forClients` the way `rewire` reads
  /// it. A withheld profile still exists, so an entry for it is not stale: it
  /// has a row of its own in the pane, and the next write takes it out.
  static var serving: Set<String> {
    Set(ProfileStore.shared.profiles.map(\.id))
  }

  /// Take out the entries Bastion wrote for profiles that no longer exist.
  ///
  /// The third door, beside `unwire` (every entry of ours) and `removeEntry`
  /// (exactly one of somebody else's). What makes it worth its own path is that
  /// neither of the other two can express it: unwiring a client to clear four
  /// dead entries would take the seventeen working ones with it, and
  /// `removing(key:)` refuses a key `isOurs` claims.
  ///
  /// Never called unattended. `rewire` runs from a profile save and is gated on
  /// `autoWires` for a reason this path makes sharper: a Debug build keeps its
  /// own `profiles.json`, so `serving` there is not the user's profile set, and
  /// a sweep from that instance would read every real entry as stale. Requiring
  /// a press keeps the one instance that would get the answer wrong out of it.
  @discardableResult
  static func removeStaleEntries(_ client: Client, serving: Set<String>) throws -> URL? {
    try retryingIfChanged(client.configURL) {
      try removeStaleEntriesOnce(client, serving: serving)
    }
  }

  private static func removeStaleEntriesOnce(_ client: Client, serving: Set<String>) throws -> URL?
  {
    let stamp = WiringFile.stamp(of: client.configURL)
    guard stamp != .absent else { return nil }
    let backup: URL?
    let removed: Int
    switch client.format {
    case .toml:
      let document = try WiringTOML.read(client.configURL)
      let stripped = ClientWiringMerge.removingStale(
        from: [client.rootKey: document.servers], rootKey: client.rootKey, serving: serving)
      removed = document.servers.count - servers(stripped, client.rootKey).count
      backup = try splice(
        client, document, into: servers(stripped, client.rootKey), expecting: stamp)
    case .json:
      let root = try WiringFile.readJSON(client.configURL)
      let before = (root[client.rootKey] as? [String: Any])?.count ?? 0
      let stripped = ClientWiringMerge.removingStale(
        from: root, rootKey: client.rootKey, serving: serving)
      removed = before - servers(stripped, client.rootKey).count
      backup = try ClientWiringMerge.write(
        stripped, to: client.configURL, backupSuffix: "bastion-backup", expecting: stamp)
    }
    ClientConfigRevision.shared.bump()
    hostLog(
      "wiring", .info,
      "\(client.displayName): removed \(removed) stale entr\(removed == 1 ? "y" : "ies")")
    return backup
  }

  /// Take out one entry Bastion did not write.
  ///
  /// The counterpart to `unwire`, and pointed the other way: that removes every
  /// entry of ours, this removes exactly one of somebody else's — a server that
  /// was configured by hand and has since been moved into Bastion. Which is why
  /// `ClientWiringMerge.removing` refuses a key `isOurs` claims: the two paths
  /// must not be able to do each other's job by accident.
  ///
  /// `folder` names a Claude Code project block. `nil` is the global scope.
  @discardableResult
  static func removeEntry(
    _ key: String,
    from client: Client,
    inProject folder: String? = nil
  ) throws -> URL? {
    try retryingIfChanged(client.configURL) {
      try removeEntryOnce(key, from: client, inProject: folder)
    }
  }

  private static func removeEntryOnce(
    _ key: String,
    from client: Client,
    inProject folder: String?
  ) throws -> URL? {
    let stamp = WiringFile.stamp(of: client.configURL)
    guard stamp != .absent else { return nil }
    let backup: URL?
    switch client.format {
    case .toml:
      // Through `removing` rather than around it. Its refusal of a key `isOurs`
      // claims is what keeps this door and `unwire`'s from doing each other's
      // job, and that has to have exactly one implementation.
      let document = try WiringTOML.read(client.configURL)
      let stripped = ClientWiringMerge.removing(
        key: key, from: [client.rootKey: document.servers], rootKey: client.rootKey)
      backup = try splice(
        client, document, into: servers(stripped, client.rootKey), expecting: stamp)
    case .json:
      let root = try WiringFile.readJSON(client.configURL)
      let stripped =
        folder.map { ClientWiringMerge.removing(key: key, inProject: $0, from: root) }
        ?? ClientWiringMerge.removing(key: key, from: root, rootKey: client.rootKey)
      backup = try ClientWiringMerge.write(
        stripped, to: client.configURL, backupSuffix: "bastion-backup", expecting: stamp)
    }
    ClientConfigRevision.shared.bump()
    hostLog(
      "wiring", .info,
      "\(client.displayName): removed '\(key)'" + (folder.map { " from \($0)" } ?? ""))
    return backup
  }

  /// Reveal the config in Finder, for someone who would rather look than trust.
  static func reveal(_ client: Client) {
    NSWorkspace.shared.activateFileViewerSelecting([client.configURL])
  }

  // MARK: - Writing TOML

  /// The TOML half of a write, in one rule: run the same dictionary policy the
  /// JSON clients run, diff what it did, and splice the difference.
  ///
  /// Deriving the change from `ClientWiringMerge`'s own output rather than
  /// re-deciding it here is what keeps this from being a second implementation
  /// of the rules that matter -- the rename cleanup, the refusal to sweep up
  /// another profile's entry, the refusal to remove one of ours through the
  /// wrong door. There is one implementation and this reads its answer.
  private static func splice(
    _ client: Client,
    _ document: WiringTOML.Document,
    into after: [String: Any],
    upserting entries: [String: [String: Any]] = [:],
    expecting: WiringFile.Stamp? = nil
  ) throws -> URL? {
    let removed = Set(document.tables.keys).subtracting(after.keys)
    let text = WiringTOML.spliced(document, removing: removed, upserting: entries)
    // A write that changes nothing is still a write to somebody else's file:
    // a new backup, a new mtime, and a client told to restart for no reason.
    guard text != document.text else { return nil }
    return try WiringFile.write(
      Data(text.utf8), to: client.configURL, backupSuffix: "bastion-backup", expecting: expecting)
  }

  /// The servers dictionary a merge produced, unwrapped from its synthetic root.
  private static func servers(_ root: [String: Any], _ key: String) -> [String: Any] {
    root[key] as? [String: Any] ?? [:]
  }
}

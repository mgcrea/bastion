import Foundation

/// The folders each client's last write left holding a project file of
/// Bastion's.
///
/// Claude Code's project blocks need no ledger: they all live in one file, and
/// `isOurs` finds every one of them there. A project file can be in any folder
/// on the Mac, so this is how a folder taken out of a workspace, or a profile
/// moved back to Everywhere, is found again and emptied. Per instance, in
/// Application Support, like every other store: a Debug build keeps its own.
@MainActor
enum ProjectFileLedger {
  private static var url: URL { AppSupport.directory.appendingPathComponent("project-files.json") }
  private static var cache: [String: Set<String>]?

  /// Set when the file is there and would not decode. Writing project files
  /// from an empty ledger would treat every file Bastion wrote as somebody
  /// else's, and saving would lose the list for good, so both wait: the rule
  /// `StoreFile` applies to every other store.
  private(set) static var unreadable = false

  static var all: [String: Set<String>] {
    if let cache { return cache }
    var loaded: [String: Set<String>] = [:]
    if let data = try? Data(contentsOf: url) {
      if let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
        loaded = decoded.mapValues(Set.init)
      } else {
        unreadable = true
        hostLog(
          "wiring", .error, "\(url.path) could not be read; project files are left as they are")
      }
    }
    cache = loaded
    return loaded
  }

  static func folders(_ client: String) -> Set<String> { all[client] ?? [] }

  static func record(_ client: String, _ folders: Set<String>) {
    var next = all
    next[client] = folders.isEmpty ? nil : folders
    guard next != all, !unreadable else { return }
    cache = next
    AppSupport.ensureDirectory()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
      try encoder.encode(next.mapValues { $0.sorted() }).write(to: url, options: .atomic)
    } catch {
      hostLog("wiring", .error, "could not save the project file ledger: \(error)")
    }
  }

  /// Every client's folders, by the layout its files take.
  static var byLayout: [ProjectFiles.Layout: Set<String>] {
    var out: [ProjectFiles.Layout: Set<String>] = [:]
    for (client, folders) in all {
      guard let layout = ProjectFiles.Layout.forFamily(ClientIdentity.family(of: client)) else {
        continue
      }
      out[layout, default: []].formUnion(folders)
    }
    return out
  }
}

/// A client's gateway token, in a file only this user can read.
///
/// What the project files name instead of the token itself: Grok reads it
/// through `bearer_token_file`, bastion-bridge through `--token-file=`. The
/// same token the client's own config already carries, so this widens nothing:
/// it is one more copy in the user's Library, not a copy in a repository.
enum ClientTokenFile {
  static func url(for client: String) -> URL {
    AppSupport.directory.appendingPathComponent("client-tokens", isDirectory: true)
      .appendingPathComponent(client)
  }

  static func write(_ token: String, for client: String) throws {
    let manager = FileManager.default
    let file = url(for: client)
    let folder = file.deletingLastPathComponent()
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    // Every time, not only when this call made it.
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    if (try? String(contentsOf: file, encoding: .utf8)) == token + "\n" { return }
    // Created 0600 under a temporary name and renamed over: an `.atomic`
    // write creates the file under the umask first, readable by anyone on the
    // Mac until a chmod catches up.
    let temporary = folder.appendingPathComponent(".\(client)-\(UUID().uuidString)")
    guard
      manager.createFile(
        atPath: temporary.path, contents: Data((token + "\n").utf8),
        attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path]) }
    guard rename(temporary.path, file.path) == 0 else {
      let reason = String(cString: strerror(errno))
      try? manager.removeItem(at: temporary)
      throw CocoaError(
        .fileWriteUnknown,
        userInfo: [NSFilePathErrorKey: file.path, NSLocalizedFailureReasonErrorKey: reason])
    }
  }

  static func remove(for client: String) {
    try? FileManager.default.removeItem(at: url(for: client))
  }
}

extension ClientWiring {
  /// The entry a project file holds for one profile. No token in it: Grok's
  /// names the token file, Codex's and agy's spawn the bridge with it.
  static func projectFileEntry(for profile: Profile, client: Client) -> [String: Any] {
    let tokenFile = ClientTokenFile.url(for: client.id).path
    switch client.projectFiles {
    case .grok:
      guard case .http(let url) = reach(for: profile, transport: .http) else { return [:] }
      return ["url": url, "bearer_token_file": tokenFile]
    case .codex, .antigravity, nil:
      guard case .bridge(let command, let args) = reach(for: profile, transport: .bridge) else {
        return [:]
      }
      return ["command": command, "args": args + ["--token-file=\(tokenFile)"]]
    }
  }

  /// Bring every folder's project file for `client` in line with the
  /// workspaces. Called by `wire` after the client's own config is written.
  ///
  /// Never throws: the client's own config is already written by then, and
  /// telling the caller the wire failed would be false. Every refusal is in
  /// the log and in the client pane.
  static func writeProjectFiles(_ client: Client) {
    guard let layout = client.projectFiles else { return }
    _ = ProjectFileLedger.all
    if ProjectFileLedger.unreadable { return }
    let planned = projectEntries(for: client)
    let desired = planned.mapValues { byProfile in
      Dictionary(
        byProfile.map { profile, key in (key, projectFileEntry(for: profile, client: client)) },
        uniquingKeysWith: { first, _ in first })
    }.filter { !$0.value.isEmpty }
    if !desired.isEmpty {
      do {
        try ClientTokenFile.write(token(for: client), for: client.id)
      } catch {
        // Entries naming a token file that is not there would fail in the
        // client with nothing on Bastion's side saying why.
        hostLog(
          "wiring", .error,
          "\(client.displayName): project files left as they are — could not write the token "
            + "file: \(error.localizedDescription)")
        return
      }
    }
    reconcileProjectFiles(client, layout: layout, desired: desired)
  }

  /// Take every project file of Bastion's out for `client`. Unwire's half.
  static func clearProjectFiles(_ client: Client) {
    guard let layout = client.projectFiles else { return }
    _ = ProjectFileLedger.all
    if ProjectFileLedger.unreadable { return }
    reconcileProjectFiles(client, layout: layout, desired: [:])
  }

  private static func reconcileProjectFiles(
    _ client: Client, layout: ProjectFiles.Layout,
    desired: [String: [String: [String: Any]]]
  ) {
    let before = ProjectFileLedger.byLayout
    let outcome = ProjectFiles.reconcile(
      layout: layout, desired: desired, previous: ProjectFileLedger.folders(client.id),
      protected: [client.configURL.path],
      home: FileManager.default.homeDirectoryForCurrentUser.path)
    ProjectFileLedger.record(client.id, outcome.holding)
    if outcome.holding.isEmpty && desired.isEmpty { ClientTokenFile.remove(for: client.id) }
    if layout == .grok { grantGrokTrust(client, holding: outcome.holding) }
    lastProjectOutcome[client.id] = outcome
    folderStateCache[client.id] = nil
    syncExcludes(before: before, after: ProjectFileLedger.byLayout)
    ClientConfigRevision.shared.bump()

    if outcome.written + outcome.removed > 0 {
      hostLog(
        "wiring", .info,
        "\(client.displayName): wrote \(outcome.written) and removed \(outcome.removed) "
          + "\(layout.relativePath) file\(outcome.written + outcome.removed == 1 ? "" : "s")")
    }
    for (folder, why) in outcome.refused.sorted(by: { $0.key < $1.key }) {
      hostLog("wiring", .info, "\(client.displayName): left \(folder) alone — \(why)")
    }
    for (folder, why) in outcome.failures.sorted(by: { $0.key < $1.key }) {
      hostLog("wiring", .error, "\(client.displayName): \(folder) — \(why)")
    }
  }

  /// What the last write said about each folder, for the client pane. Only
  /// what reading the folder again cannot say: refusals and skipped keys.
  static var lastProjectOutcome: [String: ProjectFiles.Outcome] = [:]

  /// Trust every folder Grok would otherwise ignore, and take the grant back
  /// when the folder leaves the ledger. Runs on a rewire that changes no
  /// project file, so a folder written before this existed is covered too.
  private static func grantGrokTrust(_ client: Client, holding: Set<String>) {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let trust = GrokFolderTrust.apply(
      holding: holding,
      trustFile: home.appendingPathComponent(".grok/trusted_folders.toml").path,
      ledgerFile: AppSupport.directory.appendingPathComponent("grok-trust.json").path)
    if trust.unread {
      hostLog(
        "wiring", .error,
        "\(client.displayName): left folder trust alone — the trust file could not be read")
    } else if trust.added + trust.removed > 0 {
      hostLog(
        "wiring", .info,
        "\(client.displayName): trusted \(trust.added) folder"
          + "\(trust.added == 1 ? "" : "s") and withdrew \(trust.removed)")
    }
  }

  /// Rewrite Bastion's MCP block in every exclude file either ledger reaches.
  /// Every client's folders count, so Codex's unwire does not take Grok's line
  /// out of a repository both are written into.
  private static func syncExcludes(
    before: [ProjectFiles.Layout: Set<String>], after: [ProjectFiles.Layout: Set<String>]
  ) {
    let fs = LocalWorkspaceFileSystem()
    let previous = ProjectFiles.excludes(before, fs: fs)
    let next = ProjectFiles.excludes(after, fs: fs)
    for path in Set(previous.keys).union(next.keys).sorted() {
      do {
        try GitExclude.write(at: path, entries: next[path] ?? [], block: .mcp, fs: fs)
      } catch {
        hostLog("wiring", .error, "\(path): \(error.localizedDescription)")
      }
    }
  }

  // MARK: - What the pane shows

  struct ProjectFolderState {
    let folder: String
    let rows: [(key: String, state: ClientWiringMerge.EntryState)]
    /// Why this folder's file will not reach the client, when there is a reason.
    let note: String?
  }

  /// Each folder `client` should have a project file in, what it holds, and
  /// anything standing between that file and the client reading it.
  static func projectFolderStates(_ client: Client) -> [ProjectFolderState] {
    // Under a capture the fixture's folders are invented, and reading them
    // would draw a card of "not written" rows no golden shot has.
    guard client.projectFiles != nil, !DemoSeed.isEnabled else { return [] }
    // The pane asks on every redraw, and the answer reads a file per folder.
    // Held for a few seconds, and dropped by every write of Bastion's own.
    if let cached = folderStateCache[client.id],
      Date().timeIntervalSince(cached.at) < folderStateTTL
    {
      return cached.states
    }
    let states = readProjectFolderStates(client)
    folderStateCache[client.id] = (states, Date())
    return states
  }

  private static var folderStateCache: [String: (states: [ProjectFolderState], at: Date)] = [:]
  private static let folderStateTTL: TimeInterval = 3

  private static func readProjectFolderStates(_ client: Client) -> [ProjectFolderState] {
    guard let layout = client.projectFiles else { return [] }
    let planned = projectEntries(for: client)
    let trusted = trustedFolders(client)
    let outcome = lastProjectOutcome[client.id]
    return planned.keys.sorted().map { folder in
      let read = ProjectFiles.servers(in: folder, layout: layout)
      let servers = read.servers ?? [:]
      let rows = (planned[folder] ?? [:]).sorted { $0.value < $1.value }.map { profile, key in
        let entry = projectFileEntry(for: profile, client: client)
        let reach: ClientWiringMerge.Reach =
          ClientWiringMerge.identity(of: entry).map {
            entry["url"] != nil ? .http(url: $0) : .bridge(command: $0, args: [])
          } ?? .http(url: "")
        return (key: key, state: ClientWiringMerge.state(of: servers, key: key, reach: reach))
      }
      var note = outcome?.refused[folder] ?? outcome?.failures[folder] ?? read.problem
      if note == nil, let skipped = outcome?.skipped[folder], !skipped.isEmpty {
        note = "\(skipped.joined(separator: ", ")) already taken by another server in this file"
      }
      if note == nil, let trusted, !ProjectFiles.isTrusted(folder, in: trusted) {
        note =
          "\(client.displayName) has not trusted this folder, and ignores the file until you do"
      }
      return ProjectFolderState(folder: folder, rows: rows, note: note)
    }
  }

  /// The folders the client has trusted, or nil for a client with no trust
  /// step (agy) or no file to read it from.
  private static func trustedFolders(_ client: Client) -> Set<String>? {
    let home = FileManager.default.homeDirectoryForCurrentUser
    switch client.projectFiles {
    case .codex:
      guard let text = try? String(contentsOf: client.configURL, encoding: .utf8) else {
        return []
      }
      return ProjectFiles.trustedFolders(
        in: text, table: "projects", key: "trust_level", value: "\"trusted\"")
    case .grok:
      let file = home.appendingPathComponent(".grok/trusted_folders.toml")
      guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
      return ProjectFiles.trustedFolders(
        in: text, table: "folders", key: "trusted", value: "true")
    case .antigravity, nil:
      return nil
    }
  }
}

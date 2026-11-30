import Foundation
import MCPKitWiring

/// Workspace profiles for the clients that keep project scope in a file inside
/// each folder rather than in a block of their own config.
///
/// Claude Code files a folder's servers under `projects[<folder>]` in
/// `~/.claude.json`, which `ClientWiringMerge.reconciledProjects` writes. Three
/// other clients read a file in the folder itself, each walking up from the
/// working directory, and each was measured before this was written (Codex
/// 0.172, Grok Build 1.0.92, agy 1.5.19, 2026-11-28):
///
/// - Codex reads `<folder>/.codex/config.toml`, once the folder is trusted in
///   `~/.codex/config.toml`.
/// - Grok Build reads `<folder>/.grok/config.toml`, once the folder is trusted
///   in `~/.grok/trusted_folders.toml`. Bastion grants that trust for each
///   folder it holds a project file in. A nested checkout is its own folder:
///   trusting the directory above it does not reach it.
/// - agy loads a workspace plugin, `<folder>/.agents/plugins/<name>/`, with no
///   enable step and no trust prompt, and names its servers `<name>_<key>`.
///
/// None of these files holds a token, which is what made writing them
/// defensible: a file in a repository is one `git add -A` from a public commit.
/// Grok reads the token itself, from `bearer_token_file`; Codex and agy spawn
/// bastion-bridge with `--token-file=`. The token file lives in Bastion's
/// Application Support folder, and each repository's `info/exclude` keeps the
/// config files out of `git status`.
///
/// Foundation only, besides the kit's TOML splice, so `make wiring-check`
/// compiles it and runs the writer against a throwaway folder.
enum ProjectFiles {
  enum Layout: String, CaseIterable, Sendable {
    case codex
    case grok
    case antigravity

    /// The client family each layout belongs to.
    static func forFamily(_ family: String) -> Layout? { Layout(rawValue: family) }

    /// The file Bastion writes, relative to the folder.
    var relativePath: String {
      switch self {
      case .codex: ".codex/config.toml"
      case .grok: ".grok/config.toml"
      case .antigravity: "\(pluginFolder)/mcp_config.json"
      }
    }

    /// The line in Bastion's `info/exclude` block, anchored at the repository
    /// root. agy's is the whole plugin folder, which is Bastion's alone.
    var excludeLine: String {
      switch self {
      case .codex, .grok: "/\(relativePath)"
      case .antigravity: "/\(ProjectFiles.pluginFolder)/"
      }
    }

    /// The folders Bastion may remove once they are empty, innermost first.
    var createdFolders: [String] {
      switch self {
      case .codex: [".codex"]
      case .grok: [".grok"]
      case .antigravity: [ProjectFiles.pluginFolder, ".agents/plugins", ".agents"]
      }
    }

    private var pluginFolder: String { ProjectFiles.pluginFolder }
  }

  /// agy's plugin folder. agy prefixes every server in it with the plugin's
  /// name, so a `prod-shopify` entry is `bastion_prod-shopify` there.
  static let pluginName = "bastion"
  static let pluginFolder = ".agents/plugins/\(pluginName)"

  /// The manifest that marks the plugin folder as Bastion's. Its `name` is the
  /// test: a folder at this path whose manifest names something else is
  /// somebody else's plugin, and left alone.
  static let pluginManifest: [String: Any] = [
    "name": pluginName,
    "version": "1.0.0",
    "description":
      "MCP servers Bastion assigns to this workspace. Written by Bastion: edits are overwritten.",
  ]

  // MARK: - What a file should become

  enum Plan: Equatable {
    case unchanged
    case write(String)
    /// Nothing of the user's is left: remove the file.
    case delete
    /// A file Bastion did not write, or could not read. Left as it is.
    case refused(String)
  }

  /// A folder's `config.toml`, Codex's or Grok's.
  ///
  /// `owned` says the ledger names this folder: Bastion created the file. One
  /// it did not create is the repository's own, possibly committed, and is
  /// never edited, even when it holds entries shaped like Bastion's. Those
  /// carry no token, so a teammate can commit them, and a change to a tracked
  /// file shows in `git status` whatever `info/exclude` says.
  static func planTOML(
    existing: String?, desired: [String: [String: Any]], layout: Layout, owned: Bool
  ) -> (plan: Plan, skipped: [String]) {
    guard let existing else {
      guard !desired.isEmpty else { return (.unchanged, []) }
      return (.write(WiringTOML.spliced(WiringTOML.empty, removing: [], upserting: desired)), [])
    }
    let document: WiringTOML.Document
    do {
      document = try WiringTOML.scan(existing)
    } catch {
      return (
        .refused("\(layout.relativePath) could not be read: \(error.localizedDescription)"), []
      )
    }
    let ours = document.tables.filter { ClientWiringMerge.isOurs($0.value.value) }
    guard owned else {
      if desired.isEmpty { return (.unchanged, []) }
      return (
        .refused("the folder has its own \(layout.relativePath), which Bastion leaves alone"), []
      )
    }
    // A key somebody else's block already holds is skipped rather than taken.
    let skipped = desired.keys.filter {
      document.tables[$0].map { !ClientWiringMerge.isOurs($0.value) } ?? false
    }.sorted()
    let wanted = desired.filter { !skipped.contains($0.key) }
    let removing = Set(ours.keys).subtracting(wanted.keys)
    let upserting: [String: [String: Any]]
    do {
      upserting = try ClientWiringMerge.carried(document, upserting: wanted)
    } catch {
      return (.refused(error.localizedDescription), skipped)
    }
    let text = WiringTOML.spliced(document, removing: removing, upserting: upserting)
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (.delete, skipped) }
    return (text == existing ? .unchanged : .write(text), skipped)
  }

  /// agy's plugin `mcp_config.json`. `manifest` is the plugin's `plugin.json`
  /// as found, which decides whether the folder is Bastion's at all.
  static func planPlugin(
    existing: String?, manifest: String?, desired: [String: [String: Any]], owned: Bool
  ) -> (plan: Plan, skipped: [String]) {
    if !owned, existing != nil || manifest != nil {
      if desired.isEmpty { return (.unchanged, []) }
      return (.refused("\(pluginFolder) was not written by Bastion, so it is left alone"), [])
    }
    if let manifest {
      let name =
        (try? JSONSerialization.jsonObject(with: Data(manifest.utf8)) as? [String: Any])?["name"]
        as? String
      guard name == pluginName else {
        return (.refused("\(pluginFolder) is another plugin, which Bastion leaves alone"), [])
      }
    } else if existing != nil {
      return (.refused("\(pluginFolder) has no plugin.json, so Bastion leaves it alone"), [])
    }
    var root: [String: Any] = [:]
    if let existing {
      guard
        let parsed = try? JSONSerialization.jsonObject(with: Data(existing.utf8)) as? [String: Any]
      else {
        return (.refused("\(Layout.antigravity.relativePath) could not be read as JSON"), [])
      }
      root = parsed
    }
    var servers = root["mcpServers"] as? [String: Any] ?? [:]
    let skipped = desired.keys.filter {
      servers[$0].map { !ClientWiringMerge.isOurs($0) } ?? false
    }.sorted()
    for (key, entry) in servers where ClientWiringMerge.isOurs(entry) && desired[key] == nil {
      servers.removeValue(forKey: key)
    }
    for (key, entry) in desired where !skipped.contains(key) {
      servers[key] = ClientWiringMerge.overlaid(entry, on: servers[key])
    }
    root["mcpServers"] = servers
    if servers.isEmpty && root.count == 1 {
      return (existing == nil && manifest == nil ? .unchanged : .delete, skipped)
    }
    let text = json(root)
    return (text == existing ? .unchanged : .write(text), skipped)
  }

  static func json(_ object: [String: Any]) -> String {
    let data =
      (try? JSONSerialization.data(
        withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
      ?? Data("{}".utf8)
    return String(decoding: data, as: UTF8.self) + "\n"
  }

  // MARK: - Reading a folder

  /// What Bastion's file in `folder` holds now: its servers, or why there is
  /// nothing to read. `nil` servers and `nil` problem is a folder with no file.
  static func servers(in folder: String, layout: Layout) -> (
    servers: [String: Any]?, problem: String?
  ) {
    let path = (folder as NSString).appendingPathComponent(layout.relativePath)
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return (nil, nil) }
    switch layout {
    case .codex, .grok:
      guard let document = try? WiringTOML.scan(text) else {
        return (nil, "\(layout.relativePath) could not be read")
      }
      return (document.servers, nil)
    case .antigravity:
      guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
      else { return (nil, "\(layout.relativePath) could not be read as JSON") }
      return (root["mcpServers"] as? [String: Any] ?? [:], nil)
    }
  }

  // MARK: - Writing

  struct Outcome {
    /// Folders whose file holds an entry of Bastion's after this pass: the
    /// next ledger.
    var holding: Set<String> = []
    /// Folder → why it was left alone.
    var refused: [String: String] = [:]
    /// Folder → the keys skipped there because somebody else's entry holds them.
    var skipped: [String: [String]] = [:]
    /// Folder → what went wrong writing it.
    var failures: [String: String] = [:]
    var written = 0
    var removed = 0
  }

  /// Make Bastion's entries in every folder exactly `desired`.
  ///
  /// `previous` is the ledger: the folders the last pass left holding an entry.
  /// Unlike Claude Code's one file there is no index to scan for where Bastion
  /// wrote, so a folder taken out of a workspace is found through the ledger
  /// and emptied here. It is also what says a file is Bastion's to edit.
  ///
  /// `protected` holds files that must never be written as a project file,
  /// whatever folder resolves to them: the client's own global config. A
  /// workspace given the home folder, or a repository whose `.codex` is a link
  /// to `~/.codex`, would otherwise make `~/.codex/config.toml` a project file
  /// and strip every global entry from it. `home` is refused outright for the
  /// same reason: agy reads `~/.agents` as its global customization folder.
  static func reconcile(
    layout: Layout, desired: [String: [String: [String: Any]]], previous: Set<String>,
    protected: Set<String> = [], home: String? = nil
  ) -> Outcome {
    var outcome = Outcome()
    let protected = Set(protected.map(resolved))
    for folder in Set(desired.keys).union(previous).sorted() {
      let wanted = desired[folder] ?? [:]
      // A folder that has gone away has nothing to clean up, and creating it
      // again to write into would resurrect a deleted repository's name. It
      // stays in the ledger: an unmounted volume comes back.
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        if previous.contains(folder) { outcome.holding.insert(folder) }
        continue
      }
      let target = (folder as NSString).appendingPathComponent(layout.relativePath)
      if resolved(folder) == home.map(resolved) || protected.contains(resolved(target)) {
        outcome.refused[folder] =
          "this folder's \(layout.relativePath) is the client's own global config"
        continue
      }
      let owned = previous.contains(folder)
      var wrote = false
      do {
        let (plan, skipped) = try planFolder(
          folder: folder, layout: layout, desired: wanted, owned: owned)
        if !skipped.isEmpty { outcome.skipped[folder] = skipped }
        switch plan {
        case .unchanged: break
        case .write(let text):
          try write(text, folder: folder, layout: layout)
          outcome.written += 1
          wrote = true
        case .delete:
          try remove(folder: folder, layout: layout)
          outcome.removed += 1
        case .refused(let why):
          outcome.refused[folder] = why
        }
      } catch {
        outcome.failures[folder] = error.localizedDescription
      }
      // Kept while the file is there and cannot be read: it is still
      // Bastion's, and forgetting it would leave it unexcluded and orphaned.
      // Only a file Bastion owns or has just written: one holding entries
      // shaped like Bastion's is still the repository's own, and taking it
      // into the ledger would make it Bastion's to edit on the next pass.
      let read = servers(in: folder, layout: layout)
      let holds = read.servers?.values.contains { ClientWiringMerge.isOurs($0) } == true
      if (owned || wrote) && holds || (owned && read.problem != nil) {
        outcome.holding.insert(folder)
      }
    }
    return outcome
  }

  private static func resolved(_ path: String) -> String {
    ((path as NSString).resolvingSymlinksInPath as NSString).standardizingPath
  }

  private static func planFolder(
    folder: String, layout: Layout, desired: [String: [String: Any]], owned: Bool
  ) throws -> (plan: Plan, skipped: [String]) {
    let path = (folder as NSString).appendingPathComponent(layout.relativePath)
    let existing = try contents(path)
    switch layout {
    case .codex, .grok:
      return planTOML(existing: existing, desired: desired, layout: layout, owned: owned)
    case .antigravity:
      let manifest = try contents(
        (folder as NSString).appendingPathComponent("\(pluginFolder)/plugin.json"))
      return planPlugin(existing: existing, manifest: manifest, desired: desired, owned: owned)
    }
  }

  /// nil for a file that is not there; a throw for one that is there and
  /// cannot be read, which must not be planned against as if it were empty.
  private static func contents(_ path: String) throws -> String? {
    guard (try? FileManager.default.attributesOfItem(atPath: path)) != nil else { return nil }
    return try String(contentsOfFile: path, encoding: .utf8)
  }

  private static func write(_ text: String, folder: String, layout: Layout) throws {
    let manager = FileManager.default
    let path = (folder as NSString).appendingPathComponent(layout.relativePath)
    try manager.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    if layout == .antigravity {
      let manifest = (folder as NSString).appendingPathComponent("\(pluginFolder)/plugin.json")
      if !manager.fileExists(atPath: manifest) {
        try json(pluginManifest).write(toFile: manifest, atomically: true, encoding: .utf8)
      }
    }
    // Through a symlink, to the file it names, as `GitExclude.write` does.
    try text.write(
      toFile: (path as NSString).resolvingSymlinksInPath, atomically: true, encoding: .utf8)
  }

  private static func remove(folder: String, layout: Layout) throws {
    let manager = FileManager.default
    let path = (folder as NSString).appendingPathComponent(layout.relativePath)
    if (try? manager.attributesOfItem(atPath: path)) != nil { try manager.removeItem(atPath: path) }
    if layout == .antigravity {
      let manifest = (folder as NSString).appendingPathComponent("\(pluginFolder)/plugin.json")
      try? manager.removeItem(atPath: manifest)
    }
    // rmdir(2), which refuses a folder with anything left in it. `removeItem`
    // would take the rest of somebody's `.codex` with it.
    for relative in layout.createdFolders {
      let directory = (folder as NSString).appendingPathComponent(relative)
      guard rmdir(directory) == 0 else { break }
    }
  }

  // MARK: - Worktrees

  /// The linked worktrees of the repository at `key`.
  ///
  /// Claude Code applies a repository's project block in every worktree of it.
  /// A file is not shared that way: it is untracked, so a worktree's checkout
  /// does not have it, and every one of these clients stops walking up at the
  /// worktree's own root. So each worktree gets its own copy. Read from
  /// `.git/worktrees/<name>/gitdir`, which names the worktree's `.git` file,
  /// rather than by running git.
  static func worktrees(of key: String, fs: WorkspaceFileSystem) -> [String] {
    let admin = (key as NSString).appendingPathComponent(".git/worktrees")
    guard fs.isDirectory(admin) else { return [] }
    return fs.children(admin).sorted().compactMap { name in
      let file = ((admin as NSString).appendingPathComponent(name) as NSString)
        .appendingPathComponent("gitdir")
      guard let named = fs.contents(file)?.trimmingCharacters(in: .whitespacesAndNewlines),
        named.hasPrefix("/")
      else { return nil }
      let folder = (named as NSString).deletingLastPathComponent
      guard fs.isDirectory(folder) else { return nil }
      return fs.canonical(folder)
    }
  }

  // MARK: - Excludes

  /// Each exclude file → the lines Bastion's MCP block in it should hold, for
  /// the folders every client's ledger names. A worktree's folder resolves to
  /// its repository's shared file, and its lines are the same anchored paths.
  static func excludes(
    _ holding: [Layout: Set<String>], fs: WorkspaceFileSystem
  ) -> [String: [String]] {
    var lines: [String: Set<String>] = [:]
    for (layout, folders) in holding {
      for folder in folders {
        guard let path = GitExclude.path(forKey: folder, fs: fs) else { continue }
        lines[path, default: []].insert(layout.excludeLine)
      }
    }
    return lines.mapValues { $0.sorted() }
  }

  // MARK: - Trust

  /// The folders a client has trusted, read from the file it keeps them in:
  /// `[projects."<path>"]` with `trust_level = "trusted"` in Codex's
  /// `config.toml`, `[folders."<path>"]` with `trusted = true` in Grok's
  /// `trusted_folders.toml`.
  ///
  /// A line scan rather than a TOML parser, and it only has to recognise the
  /// shape both tools write. It informs a hint in the client pane and gates
  /// nothing.
  static func trustedFolders(in text: String, table: String, key: String, value: String)
    -> Set<String>
  {
    var out: Set<String> = []
    var current: String?
    let prefix = "[\(table).\""
    for raw in text.components(separatedBy: .newlines) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("[") {
        current = nil
        guard line.hasPrefix(prefix), line.hasSuffix("\"]") else { continue }
        let body = line.dropFirst(prefix.count).dropLast(2)
        current = body.replacingOccurrences(of: "\\\\", with: "\\")
          .replacingOccurrences(of: "\\\"", with: "\"")
        continue
      }
      guard let folder = current else { continue }
      let parts = line.split(separator: "=", maxSplits: 1).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      if parts.count == 2, parts[0] == key, parts[1] == value { out.insert(folder) }
    }
    return out
  }

  /// Whether `folder`, or a folder above it, is among `trusted`.
  static func isTrusted(_ folder: String, in trusted: Set<String>) -> Bool {
    var path = folder
    while true {
      if trusted.contains(path) { return true }
      let parent = (path as NSString).deletingLastPathComponent
      if parent == path || parent.isEmpty { return false }
      path = parent
    }
  }
}

/// Grok Build's folder-trust file, kept in step with the project files.
///
/// A session reads `.grok/config.toml` only after the folder is trusted, and
/// trust of a parent does not cover a nested git checkout, so each folder
/// Bastion holds a file in is named on its own. `trusted = false` is a
/// decision and is not overwritten. A grant is taken back when the folder
/// stops holding a project file, and only while its table is still the two
/// keys written here.
enum GrokFolderTrust {
  struct Plan: Equatable {
    var text: String
    var granted: Set<String>
  }

  /// `granted` is the folders whose trust entry Bastion added, and still owns.
  static func plan(
    existing: String?, holding: Set<String>, granted: Set<String>, now: Int
  ) -> Plan {
    let parsed = parse(existing ?? "")
    var kept: [Block] = []
    var owned: Set<String> = []
    var seen: Set<String> = []
    for block in parsed {
      guard let path = block.path else {
        kept.append(block)
        continue
      }
      seen.insert(path)
      let ours = granted.contains(path)
      if !holding.contains(path) {
        if ours && block.removable { continue }
        kept.append(block)
        continue
      }
      kept.append(block)
      if ours && block.trusted == true { owned.insert(path) }
    }
    var adding: [Block] = []
    for path in holding.subtracting(seen).sorted() {
      adding.append(entry(path, now: now))
      owned.insert(path)
    }
    if adding.isEmpty && kept.count == parsed.count {
      return Plan(text: existing ?? "", granted: owned)
    }
    return Plan(text: render(kept + adding), granted: owned)
  }

  /// Bring `trustFile` in line with `holding`. A file that is present and
  /// cannot be read is left as it is: planning from nothing would grant and
  /// revoke against an empty document.
  static func apply(
    holding: Set<String>, trustFile: String, ledgerFile: String,
    now: Int = Int(Date().timeIntervalSince1970)
  ) -> Outcome {
    let manager = FileManager.default
    let existing: String?
    if manager.fileExists(atPath: trustFile) {
      guard let text = try? String(contentsOfFile: trustFile, encoding: .utf8) else {
        return Outcome(added: 0, removed: 0, unread: true)
      }
      existing = text
    } else {
      existing = nil
    }
    let prior: Set<String>
    if manager.fileExists(atPath: ledgerFile) {
      guard let data = try? Data(contentsOf: URL(fileURLWithPath: ledgerFile)),
        let names = try? JSONDecoder().decode([String].self, from: data)
      else { return Outcome(added: 0, removed: 0, unread: true) }
      prior = Set(names)
    } else {
      prior = []
    }
    let planned = plan(existing: existing, holding: holding, granted: prior, now: now)
    if planned.text != (existing ?? "") {
      do {
        try manager.createDirectory(
          atPath: (trustFile as NSString).deletingLastPathComponent,
          withIntermediateDirectories: true)
        try planned.text.write(toFile: trustFile, atomically: true, encoding: .utf8)
      } catch {
        return Outcome(added: 0, removed: 0, unread: true)
      }
    }
    if planned.granted != prior {
      do {
        try manager.createDirectory(
          atPath: (ledgerFile as NSString).deletingLastPathComponent,
          withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(planned.granted.sorted()).write(
          to: URL(fileURLWithPath: ledgerFile), options: .atomic)
      } catch {
        return Outcome(added: 0, removed: 0, unread: true)
      }
    }
    return Outcome(
      added: planned.granted.subtracting(prior).count,
      removed: prior.subtracting(planned.granted).count,
      unread: false)
  }

  struct Outcome: Equatable {
    var added: Int
    var removed: Int
    /// The trust file or the grant ledger was present and could not be read.
    var unread: Bool
  }

  private struct Block {
    var path: String?
    var lines: [String]
    var trusted: Bool?
    /// `trusted = true` and nothing besides `decided_at`. Safe to delete.
    var removable: Bool
  }

  private static func entry(_ path: String, now: Int) -> Block {
    Block(
      path: path,
      lines: ["[folders.\"\(quoted(path))\"]", "trusted = true", "decided_at = \(now)"],
      trusted: true, removable: true)
  }

  private static func parse(_ text: String) -> [Block] {
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    var blocks: [Block] = []
    var raw: [String] = []
    var index = 0
    func flush() {
      if !raw.isEmpty {
        blocks.append(Block(path: nil, lines: raw, trusted: nil, removable: false))
        raw = []
      }
    }
    while index < lines.count {
      let line = lines[index]
      guard let path = folderPath(line.trimmingCharacters(in: .whitespaces)) else {
        raw.append(line)
        index += 1
        continue
      }
      flush()
      var body = [line]
      index += 1
      var trusted: Bool?
      var removable = true
      var sawTrusted = false
      while index < lines.count {
        let next = lines[index]
        let trimmed = next.trimmingCharacters(in: .whitespaces)
        // A blank line is the gap before the next table, not part of this one.
        if trimmed.isEmpty || trimmed.hasPrefix("[") { break }
        body.append(next)
        index += 1
        let parts = trimmed.split(separator: "=", maxSplits: 1).map {
          $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 2 else {
          removable = false
          continue
        }
        switch parts[0] {
        case "trusted":
          sawTrusted = true
          if parts[1] == "true" {
            trusted = true
          } else if parts[1] == "false" {
            trusted = false
            removable = false
          } else {
            removable = false
          }
        case "decided_at":
          if Int(parts[1]) == nil { removable = false }
        default:
          removable = false
        }
      }
      if !sawTrusted { removable = false }
      blocks.append(Block(path: path, lines: body, trusted: trusted, removable: removable))
    }
    flush()
    return blocks
  }

  private static func render(_ blocks: [Block]) -> String {
    var lines: [String] = []
    for block in blocks {
      if block.path != nil, let last = lines.last, last != "" { lines.append("") }
      for line in block.lines where !(line.isEmpty && lines.last == "") {
        lines.append(line)
      }
    }
    while lines.first == "" { lines.removeFirst() }
    while lines.last == "" { lines.removeLast() }
    guard !lines.isEmpty else { return "" }
    return lines.joined(separator: "\n") + "\n"
  }

  private static func folderPath(_ line: String) -> String? {
    let prefix = "[folders.\""
    guard line.hasPrefix(prefix), line.hasSuffix("\"]") else { return nil }
    let body = line.dropFirst(prefix.count).dropLast(2)
    return body.replacingOccurrences(of: "\\\\", with: "\\")
      .replacingOccurrences(of: "\\\"", with: "\"")
  }

  private static func quoted(_ path: String) -> String {
    var out = ""
    for character in path {
      if character == "\\" || character == "\"" { out.append("\\") }
      out.append(character)
    }
    return out
  }
}

import Foundation

/// A named set of folders and the profiles that should appear only there.
///
/// Folders are stored as picked, never as resolved: a parent folder's
/// repositories change as things are cloned, and the answer is recomputed on
/// every wire. Profile ids are `<name>/<server>`, and an id whose profile no
/// longer exists is kept rather than pruned, the way `ProfileStore` keeps rows
/// for a server that is not installed.
nonisolated struct Workspace: Codable, Equatable, Identifiable {
  var name: String
  var folders: [String]
  var profiles: [String]
  /// Skill ids (`<source>:<skill>`) linked only into this workspace's
  /// repositories. Absent from a file written before skills existed.
  var skills: [String]
  /// Profile id → the client ids that ALSO get that profile in their global
  /// list, the way a profile in no workspace is. For a client with no folders
  /// to scope to, Claude Desktop above all, this is the only way a workspace
  /// profile reaches it short of moving the profile to Everywhere, which puts
  /// it in every client.
  ///
  /// Client ids are full ids (`claude-code@skitrust`, not the family), because
  /// each Claude Code config directory is a client of its own. An id no client
  /// on this Mac has is kept, as a dead profile id is: the list travels to
  /// other Macs, whose clients differ. Only profiles in `profiles` count;
  /// `pruned` drops the rest. Absent from a file written before it existed,
  /// and left out of the file while empty.
  var globalIn: [String: [String]]
  var id: String { name }

  init(
    name: String, folders: [String], profiles: [String], skills: [String] = [],
    globalIn: [String: [String]] = [:]
  ) {
    self.name = name
    self.folders = folders
    self.profiles = profiles
    self.skills = skills
    self.globalIn = globalIn
  }

  private enum CodingKeys: String, CodingKey { case name, folders, profiles, skills, globalIn }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    name = try container.decode(String.self, forKey: .name)
    folders = try container.decode([String].self, forKey: .folders)
    profiles = try container.decode([String].self, forKey: .profiles)
    skills = try container.decodeIfPresent([String].self, forKey: .skills) ?? []
    globalIn = try container.decodeIfPresent([String: [String]].self, forKey: .globalIn) ?? [:]
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(name, forKey: .name)
    try container.encode(folders, forKey: .folders)
    try container.encode(profiles, forKey: .profiles)
    try container.encode(skills, forKey: .skills)
    if !globalIn.isEmpty { try container.encode(globalIn, forKey: .globalIn) }
  }

  /// `globalIn` holding only this workspace's profiles, each list sorted and
  /// without repeats, and no empty list. Every path that saves a workspace
  /// goes through it, so a profile taken out of a workspace takes its clients
  /// with it.
  func pruned() -> Workspace {
    var next = self
    let members = Set(profiles)
    next.globalIn = globalIn.reduce(into: [:]) { out, pair in
      guard members.contains(pair.key) else { return }
      let clients = Array(Set(pair.value)).sorted()
      if !clients.isEmpty { out[pair.key] = clients }
    }
    return next
  }

  /// The clients that also get `profileID` in their global list.
  func clients(alsoGlobal profileID: String) -> Set<String> {
    profiles.contains(profileID) ? Set(globalIn[profileID] ?? []) : []
  }
}

/// The questions resolution asks of a disk, so `wiring-check` can answer them
/// from a fixture.
nonisolated protocol WorkspaceFileSystem {
  func isDirectory(_ path: String) -> Bool
  func isFile(_ path: String) -> Bool
  func contents(_ path: String) -> String?
  /// Entry names, not paths.
  func children(_ path: String) -> [String]
  /// Symlinks resolved, no trailing slash.
  func canonical(_ path: String) -> String
}

nonisolated struct LocalWorkspaceFileSystem: WorkspaceFileSystem {
  func isDirectory(_ path: String) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &directory)
      && directory.boolValue
  }

  func isFile(_ path: String) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &directory)
      && !directory.boolValue
  }

  func contents(_ path: String) -> String? {
    try? String(contentsOfFile: path, encoding: .utf8)
  }

  func children(_ path: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
  }

  /// `realpath(3)`, and deliberately not `URL.resolvingSymlinksInPath()`: that
  /// one strips a leading `/private`, turning `/private/tmp/x` into `/tmp/x`,
  /// while Claude Code keys a project by the physical path its process sees
  /// (`getcwd`), which keeps it. A block filed under the `/tmp` spelling is one
  /// Claude Code never reads.
  func canonical(_ path: String) -> String {
    let expanded = ((path as NSString).expandingTildeInPath as NSString).standardizingPath
    guard let resolved = realpath(expanded, nil) else { return expanded }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}

/// Where a workspace's profiles get written, in the unit Claude Code reads.
///
/// Measured on 2026-09-22 with `claude mcp add --scope local`: inside a git
/// repository Claude Code files a project block under the repository ROOT and
/// applies it in every subfolder; a worktree, including one under
/// `<repo>/.claude/worktrees/`, resolves to the main repository; outside git
/// the block applies to that exact folder and no subfolder inherits it. So a
/// parent folder such as `~/Projects/rgis` reaches nothing by itself, and has
/// to be expanded into the repositories under it.
nonisolated enum WorkspaceScope {
  /// How far below a picked folder the scan looks for repositories.
  static let scanDepth = 3

  /// The key Claude Code files a session started at `path` under, when `path`
  /// is inside a git repository. `nil` when it is not.
  static func projectKey(containing path: String, fs: WorkspaceFileSystem) -> String? {
    var directory = fs.canonical(path)
    while true {
      if let key = repositoryKey(at: directory, fs: fs) { return key }
      let parent = (directory as NSString).deletingLastPathComponent
      if parent == directory || parent.isEmpty { return nil }
      directory = parent
    }
  }

  /// Every key a set of picked folders reaches.
  ///
  /// A folder inside a repository is that repository. Any other folder is
  /// itself, as an exact key, plus every repository found beneath it, plus
  /// every plain folder on the way down to one. Claude Code applies a block
  /// outside git to that exact folder and nothing below it, so without those a
  /// session started in `~/Projects/rgis/rgis-ai`, between the picked folder
  /// and its repositories, got nothing. A plain folder with no repository
  /// beneath it is left out, so a folder of assets never becomes a block.
  static func projectKeys(for folders: [String], fs: WorkspaceFileSystem) -> Set<String> {
    var keys: Set<String> = []
    for folder in folders {
      let path = fs.canonical(folder)
      guard fs.isDirectory(path) else { continue }
      if let key = projectKey(containing: path, fs: fs) {
        keys.insert(key)
        continue
      }
      keys.insert(path)
      scan(path, depth: 1, fs: fs, into: &keys)
    }
    return keys
  }

  /// Whether a change FSEvents reported at `path` can change what a scan finds.
  ///
  /// Only a change outside every repository can: a clone lands in its parent,
  /// `git init` writes into a plain folder, and a deleted repository is a change
  /// to its parent. Edits, builds and git's own churn inside a repository are
  /// the bulk of what a watched tree reports, and none of them moves a key.
  static func isRelevantChange(_ path: String, repositoryKeys: Set<String>) -> Bool {
    let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    return !repositoryKeys.contains { trimmed == $0 || trimmed.hasPrefix($0 + "/") }
  }

  /// Which live profiles each key gets. A key two workspaces reach gets both
  /// sets; an id with no live profile behind it gets nothing written.
  static func assignments(
    workspaces: [Workspace], existing: Set<String>, resolve: (Workspace) -> Set<String>
  ) -> [String: Set<String>] {
    var out: [String: Set<String>] = [:]
    for workspace in workspaces {
      let members = Set(workspace.profiles).intersection(existing)
      guard !members.isEmpty else { continue }
      for key in resolve(workspace) {
        out[key, default: []].formUnion(members)
      }
    }
    return out
  }

  /// Every profile id some workspace claims. These leave the global block.
  static func scopedIDs(_ workspaces: [Workspace]) -> Set<String> {
    Set(workspaces.flatMap(\.profiles))
  }

  /// The profile ids left out of one client's global block: every scoped id
  /// but the ones a workspace holding them also makes global in `client`. A
  /// profile in two workspaces is global in a client when either says so.
  static func excludedFromGlobal(_ workspaces: [Workspace], client: String) -> Set<String> {
    scopedIDs(workspaces).subtracting(alsoGlobalIDs(workspaces, client: client))
  }

  /// The scoped profile ids a workspace also makes global in `client`.
  static func alsoGlobalIDs(_ workspaces: [Workspace], client: String) -> Set<String> {
    var out = Set<String>()
    for workspace in workspaces {
      for profile in workspace.profiles
      where workspace.clients(alsoGlobal: profile).contains(client) {
        out.insert(profile)
      }
    }
    return out
  }

  /// `workspaces` after moving profiles from one section of the sidebar to
  /// another. A nil `from` or `to` is Everywhere.
  ///
  /// Into a workspace takes them out of the workspace they came from only, so a
  /// profile some tool put in two workspaces keeps the other. Into Everywhere
  /// takes them out of every workspace, because Everywhere is where a profile
  /// in none of them is. Workspaces the move does not touch come back as they
  /// were, so a move that changes nothing compares equal and saves nothing.
  static func moving(
    _ profileIDs: [String], from: String?, to: String?, in workspaces: [Workspace]
  ) -> [Workspace] {
    guard from != to else { return workspaces }
    if let to, !workspaces.contains(where: { $0.name == to }) { return workspaces }
    let moving = Set(profileIDs)
    return workspaces.map { workspace in
      var next = workspace
      if to == nil || workspace.name == from {
        next.profiles.removeAll(where: moving.contains)
      }
      if workspace.name == to {
        next.profiles = Array(Set(next.profiles).union(moving)).sorted()
      }
      return next.pruned()
    }
  }

  /// `workspaces` with one profile in `workspace` alone, or in none for nil:
  /// the profile editor's Scope menu, which unlike a drag says where the
  /// profile is rather than where it goes from where it was.
  static func scoping(_ profileID: String, to workspace: String?, in workspaces: [Workspace])
    -> [Workspace]
  {
    if let workspace, !workspaces.contains(where: { $0.name == workspace }) { return workspaces }
    return workspaces.map { candidate in
      var next = candidate
      if candidate.name == workspace {
        if !next.profiles.contains(profileID) {
          next.profiles = (next.profiles + [profileID]).sorted()
        }
      } else {
        next.profiles.removeAll { $0 == profileID }
      }
      return next.pruned()
    }
  }

  /// `workspaces` with one profile id swapped for another, for a rename.
  ///
  /// A workspace that already holds the new id (a dead profile's id is kept by
  /// design, see `Workspace`) ends up with it once. Sorted, the way
  /// `WorkspaceStore.upsert` stores them.
  static func renamingProfile(_ workspaces: [Workspace], from oldID: String, to newID: String)
    -> [Workspace]
  {
    workspaces.map { workspace in
      guard workspace.profiles.contains(oldID) else { return workspace }
      var next = workspace
      next.profiles = (next.profiles.filter { $0 != oldID && $0 != newID } + [newID]).sorted()
      // The clients follow the profile. The new id's own list, from a dead
      // profile of that id kept by design, joins them.
      if let clients = next.globalIn.removeValue(forKey: oldID) {
        next.globalIn[newID, default: []] += clients
      }
      return next.pruned()
    }
  }

  // MARK: - Private

  /// The key for a directory that holds `.git` itself, or nil.
  ///
  /// Canonical, like the folders `projectKeys` is handed: a repository the
  /// scan reaches through a symlink, or a worktree's main repository named by
  /// a `gitdir:` that runs through one, is filed by Claude Code under the
  /// physical path, and a block under the link's spelling is never read.
  private static func repositoryKey(at directory: String, fs: WorkspaceFileSystem) -> String? {
    let git = (directory as NSString).appendingPathComponent(".git")
    if fs.isDirectory(git) { return fs.canonical(directory) }
    if fs.isFile(git) {
      return fs.canonical(mainRepository(gitFile: git, holder: directory, fs: fs))
    }
    return nil
  }

  /// A `.git` FILE is a worktree or a submodule. A worktree's `gitdir:` points
  /// at `<main>/.git/worktrees/<name>`, and Claude Code files it under
  /// `<main>`. Anything else, a submodule's `.git/modules/…` included, is keyed
  /// by the folder holding the file.
  private static func mainRepository(
    gitFile: String, holder: String, fs: WorkspaceFileSystem
  ) -> String {
    guard let text = fs.contents(gitFile),
      let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") })
    else { return holder }
    var gitdir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
    if !gitdir.hasPrefix("/") {
      gitdir = (holder as NSString).appendingPathComponent(gitdir)
    }
    gitdir = (gitdir as NSString).standardizingPath
    guard let marker = gitdir.range(of: "/.git/worktrees/", options: .backwards) else {
      return holder
    }
    return String(gitdir[..<marker.lowerBound])
  }

  /// Whether a repository was found anywhere below `directory`.
  @discardableResult
  private static func scan(
    _ directory: String, depth: Int, fs: WorkspaceFileSystem, into keys: inout Set<String>
  ) -> Bool {
    guard depth <= scanDepth else { return false }
    var found = false
    for name in fs.children(directory) where !name.hasPrefix(".") && name != "node_modules" {
      let child = (directory as NSString).appendingPathComponent(name)
      guard fs.isDirectory(child) else { continue }
      if let key = repositoryKey(at: child, fs: fs) {
        keys.insert(key)
        found = true
        continue
      }
      if scan(child, depth: depth + 1, fs: fs, into: &keys) {
        keys.insert(fs.canonical(child))
        found = true
      }
    }
    return found
  }
}

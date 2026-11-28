import Foundation

/// One of Bastion's blocks in a repository's `.git/info/exclude`.
///
/// `info/exclude` rather than `.gitignore`: it is local to the clone and never
/// committed, and it is shared by every worktree of the repository. Without it
/// `git add .` commits a symlink to `/Users/<me>/…`, or a config naming a token
/// file in somebody's Library. Only the block is Bastion's; every other line
/// comes back byte for byte.
///
/// Two blocks, each with its own markers, so the skills reconcile and the MCP
/// project files can each rewrite theirs without knowing the other exists.
nonisolated struct GitExcludeBlock: Equatable {
  let begin: String
  let end: String

  /// Workspace skills linked into `.claude/skills` and `.agents/skills`.
  static let skills = GitExcludeBlock(
    begin: "# >>> bastion skills: managed by Bastion, edits here are overwritten",
    end: "# <<< bastion skills")

  /// The MCP config files Bastion writes for workspace profiles: Codex's and
  /// Grok's `config.toml`, Antigravity's plugin folder.
  static let mcp = GitExcludeBlock(
    begin: "# >>> bastion mcp: managed by Bastion, edits here are overwritten",
    end: "# <<< bastion mcp")

  /// A block runs from a `begin` to the first `end` before the next `begin`.
  /// A `begin` with no such `end` (a hand edit, a truncated write) loses only
  /// its own line: taking everything up to some later `end`, or to the end
  /// of the file, would take the user's lines with it.
  ///
  /// A block already in the file is replaced where it stands, and only a new
  /// one goes at the end. Appending every time made two blocks in one file
  /// leapfrog each other: each pass moved its own block below the other's, so
  /// both reported a change and rewrote the file on every rewire.
  func updated(_ existing: String, entries: [String]) -> String {
    var lines = existing.components(separatedBy: "\n")
    // Where the first complete block stood. `firstIndex` always finds the
    // earliest `begin` left, so every removal after this one is at or past it
    // and the index stays true.
    var position: Int?
    while let start = lines.firstIndex(of: begin) {
      let limit = lines[(start + 1)...].firstIndex(of: begin) ?? lines.endIndex
      if let stop = lines[(start + 1)..<limit].firstIndex(of: end) {
        lines.removeSubrange(start...stop)
        if position == nil { position = start }
      } else {
        lines.remove(at: start)
      }
    }
    if let position, !entries.isEmpty {
      lines.insert(contentsOf: [begin] + entries + [end], at: position)
      return lines.joined(separator: "\n")
    }
    var text = lines.joined(separator: "\n")
    guard !entries.isEmpty else { return text }
    if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
    return text + ([begin] + entries + [end]).joined(separator: "\n") + "\n"
  }
}

nonisolated enum GitExclude {
  enum WriteError: LocalizedError {
    case unreadable(String)

    var errorDescription: String? {
      switch self {
      case .unreadable(let path):
        "\(path) could not be read as UTF-8 text, so Bastion left it unchanged"
      }
    }
  }

  /// The `info/exclude` that applies to the folder `key`, or nil outside git.
  static func path(forKey key: String, fs: WorkspaceFileSystem) -> String? {
    let git = (key as NSString).appendingPathComponent(".git")
    if fs.isDirectory(git) { return (git as NSString).appendingPathComponent("info/exclude") }
    // A `.git` FILE: a submodule, a `--separate-git-dir` repository, or a
    // worktree. Its `gitdir:` names the real git directory, and a `commondir`
    // inside that says where the shared files — info/exclude among them —
    // actually live. Answering nil here used to leave links in these
    // repositories with no exclude at all, one `git add .` from being
    // committed as symlinks into somebody's home folder.
    guard fs.isFile(git), let text = fs.contents(git),
      let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") })
    else { return nil }
    let named = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
    let gitdir = absolute(named, from: key)
    guard fs.isDirectory(gitdir) else { return nil }
    let commondir = (gitdir as NSString).appendingPathComponent("commondir")
    let shared =
      fs.contents(commondir).map {
        absolute($0.trimmingCharacters(in: .whitespacesAndNewlines), from: gitdir)
      } ?? gitdir
    return (shared as NSString).appendingPathComponent("info/exclude")
  }

  /// Rewrite `block` in the exclude file at `path`. True when the file changed.
  @discardableResult
  static func write(
    at path: String, entries: [String], block: GitExcludeBlock, fs: WorkspaceFileSystem
  ) throws -> Bool {
    // Present but unreadable, or not UTF-8: rewriting it from "" would
    // replace every line the user has there with Bastion's block alone.
    // `attributesOfItem` does not follow a symlink, so a dangling one counts.
    let present = (try? FileManager.default.attributesOfItem(atPath: path)) != nil
    if present && fs.contents(path) == nil { throw WriteError.unreadable(path) }
    let existing = fs.contents(path) ?? ""
    let next = block.updated(existing, entries: entries)
    guard next != existing else { return false }
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    // Through a symlink, to the file it names: an atomic write replaces
    // whatever is at the path, and an exclude file kept in dotfiles and
    // linked in was cut off from the copy the user maintains.
    let target = (path as NSString).resolvingSymlinksInPath
    try next.write(toFile: target, atomically: true, encoding: .utf8)
    return true
  }

  private static func absolute(_ path: String, from base: String) -> String {
    let joined = path.hasPrefix("/") ? path : (base as NSString).appendingPathComponent(path)
    return (joined as NSString).standardizingPath
  }
}

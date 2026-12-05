import Foundation

/// A folder Bastion reads skills from and never writes into.
///
/// `retired` is a removed source that still has links somewhere. Ownership is
/// "a link that points into a source", so a source forgotten outright would
/// strand its links as foreign; kept as retired, its links are recognised and
/// removed, and the row is dropped once none is left.
nonisolated struct SkillSource: Codable, Equatable, Identifiable {
  enum Kind: String, Codable {
    /// A folder whose immediate subfolders holding a `SKILL.md` are skills.
    case collection
    /// One skill folder.
    case skill
  }

  var name: String
  var path: String
  var kind: Kind
  var retired: Bool
  /// Folders this source's skills are linked into, and nowhere else, resolved
  /// the way a workspace's folders are: a repository, or every repository
  /// under a plain folder. Empty is an ordinary source, whose skills go where
  /// their choices and workspaces say. Set, it is the source-level form of a
  /// workspace scope, for a folder of skills that belong to one checkout (a
  /// release runbook) and are wrong anywhere else: every skill in it is
  /// scoped, without a workspace made only to carry them.
  var folders: [String]

  var id: String { name }

  init(
    name: String, path: String, kind: Kind, retired: Bool = false, folders: [String] = []
  ) {
    self.name = name
    self.path = path
    self.kind = kind
    self.retired = retired
    self.folders = folders
  }

  private enum CodingKeys: String, CodingKey { case name, path, kind, retired, folders }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    name = try container.decode(String.self, forKey: .name)
    path = try container.decode(String.self, forKey: .path)
    kind = try container.decode(Kind.self, forKey: .kind)
    retired = try container.decodeIfPresent(Bool.self, forKey: .retired) ?? false
    folders = try container.decodeIfPresent([String].self, forKey: .folders) ?? []
  }

  /// `folders` only when set, so a file without any folder-scoped source
  /// reads as it did before the field existed.
  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(name, forKey: .name)
    try container.encode(path, forKey: .path)
    try container.encode(kind, forKey: .kind)
    try container.encode(retired, forKey: .retired)
    if !folders.isEmpty { try container.encode(folders, forKey: .folders) }
  }
}

/// One skill folder, as found in a source.
///
/// The id is `<source>:<name>` because the name alone does not identify a
/// skill: armada, bastion and cupertino each have a `cut-a-release`.
nonisolated struct Skill: Equatable, Identifiable {
  let source: String
  /// The folder name, which is also the name the link gets.
  let name: String
  /// The skill folder as the source spells it.
  let path: String
  let description: String
  let problems: [String]
  /// Fit to link, but worth knowing: a description over the Agent Skills
  /// standard's 1024 characters but within Claude Code's own 1536, for
  /// instance, still loads there but may be skipped by a client that reads
  /// `~/.agents/skills` and holds to the stricter number.
  var warnings: [String] = []

  var id: String { "\(source):\(name)" }
  var isValid: Bool { problems.isEmpty }
}

/// What linking asks of a disk beyond what folder resolution does.
nonisolated protocol SkillFileSystem: WorkspaceFileSystem {
  /// The raw destination of a symlink, relative or absolute, or nil when the
  /// entry is not a symlink.
  func symlinkDestination(_ path: String) -> String?
  /// Whether anything is at `path`, a dangling symlink included.
  func entryExists(_ path: String) -> Bool
  /// Whether `path` is a folder whose entries can actually be read.
  /// `children` answers `[]` for a folder that is missing, unmounted or
  /// unreadable, which is not the same claim as "empty".
  func canList(_ path: String) -> Bool
}

nonisolated struct LocalSkillFileSystem: SkillFileSystem {
  private let base = LocalWorkspaceFileSystem()

  func isDirectory(_ path: String) -> Bool { base.isDirectory(path) }
  func isFile(_ path: String) -> Bool { base.isFile(path) }
  func contents(_ path: String) -> String? { base.contents(path) }
  func children(_ path: String) -> [String] { base.children(path) }

  /// `realpath(3)` fails outright on a path that does not exist, and
  /// `LocalWorkspaceFileSystem.canonical` then falls back to returning it
  /// unresolved — which hides a symlink anywhere in a MISSING path's
  /// ancestry: a dangling link, or a retired source reached through a
  /// symlinked parent, is never recognised as landing where it really does.
  /// This resolves the longest existing ancestor instead and appends
  /// whatever past it does not exist, so a missing path canonicalises as far
  /// as the disk actually lets it.
  func canonical(_ path: String) -> String {
    let expanded = ((path as NSString).expandingTildeInPath as NSString).standardizingPath
    if entryExists(expanded) { return base.canonical(expanded) }
    var existing = expanded
    var tail: [String] = []
    while existing != "/" && !existing.isEmpty && !entryExists(existing) {
      tail.append((existing as NSString).lastPathComponent)
      existing = (existing as NSString).deletingLastPathComponent
    }
    let resolved = entryExists(existing) ? base.canonical(existing) : existing
    return tail.reversed().reduce(resolved) { ($0 as NSString).appendingPathComponent($1) }
  }

  func symlinkDestination(_ path: String) -> String? {
    try? FileManager.default.destinationOfSymbolicLink(atPath: path)
  }

  func entryExists(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0
  }

  func canList(_ path: String) -> Bool {
    (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil
  }
}

/// The top-level scalar fields of a `SKILL.md` frontmatter block.
///
/// Deliberately not a YAML parser. Validation needs two strings, `name` and
/// `description`, and the shapes skills actually use for them: plain, quoted,
/// folded (`>`), literal (`|`), and a plain value wrapped onto indented lines.
/// Nested maps such as `metadata:` are read as an opaque string and ignored.
nonisolated enum SkillFrontmatter {
  static func fields(_ text: String) -> [String: String]? {
    var body = text
    if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
    body = body.replacingOccurrences(of: "\r\n", with: "\n")
    let lines = body.components(separatedBy: "\n")
    guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
      let close = lines.indices.dropFirst().first(where: {
        lines[$0].trimmingCharacters(in: .whitespaces) == "---"
      })
    else { return nil }

    var out: [String: String] = [:]
    var index = 1
    while index < close {
      let line = lines[index]
      index += 1
      guard let first = line.first, first != " ", first != "\t", first != "#",
        let colon = line.firstIndex(of: ":")
      else { continue }
      let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
      var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)

      var block: [String] = []
      while index < close,
        lines[index].hasPrefix(" ") || lines[index].hasPrefix("\t") || lines[index].isEmpty
      {
        block.append(lines[index].trimmingCharacters(in: .whitespaces))
        index += 1
      }
      while block.last?.isEmpty == true { block.removeLast() }

      if ["|", "|-", "|+"].contains(value) {
        value = block.joined(separator: "\n")
      } else if [">", ">-", ">+"].contains(value) {
        value = block.filter { !$0.isEmpty }.joined(separator: " ")
      } else if !block.isEmpty {
        value = ([value] + block.filter { !$0.isEmpty }).joined(separator: " ")
      }
      out[key] = unquoted(value)
    }
    return out
  }

  private static func unquoted(_ value: String) -> String {
    guard value.count >= 2, let first = value.first, first == value.last,
      first == "\"" || first == "'"
    else { return value }
    let inner = String(value.dropFirst().dropLast())
    return first == "'"
      ? inner.replacingOccurrences(of: "''", with: "'")
      : inner.replacingOccurrences(of: "\\\"", with: "\"")
  }
}

/// Which folders are skills, and whether each one is fit to link.
///
/// The rules are agentskills.io's, which are stricter than Claude Code's own:
/// Claude Code makes `name` optional and allows a 1,536-character description.
/// A skill that passes the strict rules loads in every client, which is the
/// point of linking it into a shared folder — except for description length,
/// where refusing anything past the strict 1024 would break skills that
/// Claude Code itself loads without complaint. So a description past 1024 is
/// only a warning, and only past Claude Code's own 1536-character limit does
/// it become a refusal.
nonisolated enum SkillCatalog {
  static let reservedNames: Set<String> = ["synced", "anthropic-skills"]
  static let nameLimit = 64
  static let descriptionLimit = 1024
  /// Claude Code's own limit, looser than the Agent Skills standard above.
  static let claudeDescriptionLimit = 1536

  static func isValidSkillName(_ name: String) -> Bool {
    !name.isEmpty && name.count <= nameLimit
      && name.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil
  }

  /// `Profile.isValidName`'s rule, repeated here because `Profile` is app-side
  /// and `make skills-check` compiles this file alone.
  static func isValidSourceName(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 64
      && name.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) != nil
  }

  static func problems(folderName: String, fields: [String: String]?) -> [String] {
    guard let fields else { return ["SKILL.md has no frontmatter between two --- lines"] }
    var out: [String] = []
    if reservedNames.contains(folderName) {
      out.append("'\(folderName)' is a name Claude Code reserves")
    }
    if let name = fields["name"], !name.isEmpty {
      if !isValidSkillName(name) {
        out.append("name '\(name)' must be 1 to 64 lowercase letters, digits and single hyphens")
      }
      if name != folderName {
        out.append("name '\(name)' differs from its folder '\(folderName)'")
      }
    } else {
      out.append("the frontmatter has no name")
    }
    let description = fields["description"] ?? ""
    if description.isEmpty {
      out.append("the frontmatter has no description")
    } else if description.count > claudeDescriptionLimit {
      out.append(
        "the description is \(description.count) characters; Claude Code's limit is \(claudeDescriptionLimit)"
      )
    }
    return out
  }

  /// What is worth knowing but not worth refusing: a description over the
  /// Agent Skills standard's 1024 characters, but still within Claude Code's
  /// own 1536, loads fine in Claude Code and only risks being skipped by a
  /// stricter client — so it is reported here, not added to `problems`.
  static func warnings(fields: [String: String]?) -> [String] {
    guard let description = fields?["description"], description.count > descriptionLimit,
      description.count <= claudeDescriptionLimit
    else { return [] }
    return [
      "the description is \(description.count) characters, over the Agent Skills standard's \(descriptionLimit); clients that read ~/.agents/skills may skip it"
    ]
  }

  static func skill(at path: String, source: String, fs: SkillFileSystem) -> Skill {
    let folder = (path as NSString).lastPathComponent
    let fields = fs.contents((path as NSString).appendingPathComponent("SKILL.md"))
      .flatMap(SkillFrontmatter.fields)
    return Skill(
      source: source, name: folder, path: path, description: fields?["description"] ?? "",
      problems: problems(folderName: folder, fields: fields), warnings: warnings(fields: fields))
  }

  /// The skills in one source, or nil when its folder is missing. The two are
  /// different claims: a missing folder is a repository not cloned or a volume
  /// not mounted, and its links must be left alone rather than removed.
  static func skills(in source: SkillSource, fs: SkillFileSystem) -> [Skill]? {
    guard fs.isDirectory(source.path) else { return nil }
    switch source.kind {
    case .skill:
      return [skill(at: source.path, source: source.name, fs: fs)]
    case .collection:
      return fs.children(source.path).sorted().compactMap { name in
        guard !name.hasPrefix(".") else { return nil }
        let path = (source.path as NSString).appendingPathComponent(name)
        guard fs.isDirectory(path),
          fs.isFile((path as NSString).appendingPathComponent("SKILL.md"))
        else { return nil }
        return skill(at: path, source: source.name, fs: fs)
      }
    }
  }

  /// Every skill of every active source, in source order, and which sources'
  /// folders exist. A retired source contributes no skills but can be
  /// available: its links are still to be recognised and removed.
  static func catalog(
    _ sources: [SkillSource], fs: SkillFileSystem
  ) -> (skills: [Skill], available: Set<String>) {
    var results: [Skill] = []
    var available: Set<String> = []
    for source in sources {
      guard let found = skills(in: source, fs: fs) else { continue }
      available.insert(source.name)
      if !source.retired { results += found }
    }
    return (results, available)
  }

  static func kind(of path: String, fs: SkillFileSystem) -> SkillSource.Kind {
    fs.isFile((path as NSString).appendingPathComponent("SKILL.md")) ? .skill : .collection
  }

  static func defaultSourceName(for path: String, taken: Set<String>) -> String {
    let folder = (path as NSString).lastPathComponent.lowercased()
    var base = String(folder.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    while base.contains("--") { base = base.replacingOccurrences(of: "--", with: "-") }
    base = base.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    if base.isEmpty { base = "source" }
    base = String(base.prefix(60))
    guard taken.contains(base) else { return base }
    var number = 2
    while taken.contains("\(base)-\(number)") { number += 1 }
    return "\(base)-\(number)"
  }
}

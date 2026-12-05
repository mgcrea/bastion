import Foundation

/// The skill sources, the choices made about their skills, and the reconcile
/// that makes every target folder match.
///
/// Every edit saves and reconciles at once, as a workspace edit rewires. The
/// catalog, targets and plan are cached here and rebuilt by `refresh`, so
/// SwiftUI bodies read them and never scan.
@MainActor
@Observable
final class SkillStore {
  static let shared = SkillStore()

  private(set) var sources: [SkillSource] = []
  /// Set when `skill-sources.json` or `skills.json` is there and would not
  /// decode. Saves refuse and the reconcile stands down while it is: with the
  /// selection read as empty, a reconcile would unlink every skill Bastion
  /// made. See `StoreFile`.
  private(set) var unreadable: StoreFile.Unreadable?
  /// Per-skill overrides of `defaultTargets`: a skill with none follows the
  /// default, and an empty set is a skill switched off.
  private(set) var choices: [String: Set<String>] = [:]
  /// The skills folders every skill of a source without folders is linked
  /// into, unless it overrides them.
  private(set) var defaultTargets: Set<String> = []
  /// Whether a default has been set at all: by a migration of choices, by a
  /// folder ticked here, by a folder adopted, or by another Mac. Until then
  /// none is synced, so a Mac that never linked a skill cannot push an empty
  /// default that unlinks every skill on the others.
  private var defaultKnown = false
  /// Set while the choices read from disk predate the default: migrated once
  /// the catalog is known, and written by the next save.
  private var needsDefault = false
  /// The source order last applied from another Mac, so a source arriving
  /// after it is put in its place (`SkillLinks.inserting`).
  private var agreedOrder: [String] = []
  /// Repository target id → the link names Bastion made or adopted there.
  /// Only these are Bastion's to relink or remove in a repository, and its
  /// keys are also the repositories to look in again after a folder leaves a
  /// workspace. See `SkillLinks.plan`.
  private(set) var repositoryLinks: [String: Set<String>] = [:]
  /// Every global target id (aliases included) a reconcile on this Mac has
  /// planned for. A global folder keeps no ledger, so a folder that is new to
  /// Bastion — a client it learned to serve in an update, a Claude profile
  /// created since — would have every link already in it read as unwanted
  /// and removed. Such a folder is seeded first, as adding a source is. Nil
  /// before the first reconcile that records it: every folder is new then.
  private var knownTargets: Set<String>?

  private(set) var catalog: [Skill] = []
  private(set) var available: Set<String> = []
  /// Global targets only. Repository targets are built per reconcile from the
  /// workspaces and `repositoryLinks`.
  private(set) var targets: [SkillTarget] = []
  /// The repository targets of the current plan, for the pane's sections.
  private(set) var repositoryTargets: [SkillTarget] = []
  private(set) var desired = SkillLinks.Desired()
  private(set) var plan = SkillLinks.Plan()
  private(set) var failures: [SkillLinker.Failure] = []
  /// What claude.ai has synced down into Claude Code's default folder. The
  /// only local view of the skills Claude Desktop's chat uses. Cached so a
  /// view body never reads the disk.
  private(set) var accountSkills: Set<String> = []

  /// What `skills.json` holds.
  struct Selection: Codable, Equatable {
    struct Choice: Codable, Equatable { var targets: [String] }
    var choices: [String: Choice] = [:]
    /// Nil until a default is set (`SkillStore.defaultKnown`).
    var defaultTargets: [String]?
    /// True once `choices` holds overrides of the default. Absent in a file
    /// written before 1.46, whose choices are migrated.
    var overrides: Bool?
    var repositoryLinks: [String: [String]] = [:]
    var knownTargets: [String]?

    init(
      choices: [String: Choice] = [:], defaultTargets: [String]? = nil, overrides: Bool? = nil,
      repositoryLinks: [String: [String]] = [:], knownTargets: [String]? = nil
    ) {
      self.choices = choices
      self.defaultTargets = defaultTargets
      self.overrides = overrides
      self.repositoryLinks = repositoryLinks
      self.knownTargets = knownTargets
    }

    private enum CodingKeys: String, CodingKey {
      case choices, defaultTargets, overrides, repositoryLinks, knownTargets
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      choices = try container.decodeIfPresent([String: Choice].self, forKey: .choices) ?? [:]
      defaultTargets = try container.decodeIfPresent([String].self, forKey: .defaultTargets)
      overrides = try container.decodeIfPresent(Bool.self, forKey: .overrides)
      repositoryLinks =
        try container.decodeIfPresent([String: [String]].self, forKey: .repositoryLinks) ?? [:]
      knownTargets = try container.decodeIfPresent([String].self, forKey: .knownTargets)
    }
  }

  struct Preview: Identifiable {
    let source: SkillSource
    let skills: [Skill]
    let choices: [String: Set<String>]
    let scopes: [String: Set<String>]
    let plan: SkillLinks.Plan
    var id: String { source.name }
  }

  enum StoreError: LocalizedError {
    case notAFolder(String)
    case invalidSourceName(String)
    case sourceNameTaken(String)
    case overlapsTarget(String, String)
    case alreadyASource(String)
    case overlapsSource(String, String)
    case unknownSource(String)
    case unknownSkill(String)
    case unknownTarget(String)
    case notACollision(String)
    case linkingOff

    var errorDescription: String? {
      switch self {
      case .notAFolder(let path): "\(path) is not a folder."
      case .invalidSourceName(let name):
        "'\(name)' cannot be a source name: lowercase letters, digits and hyphens, starting "
          + "with a letter or digit, up to 64 characters."
      case .sourceNameTaken(let name): "There is already a source named '\(name)'."
      case .overlapsTarget(let path, let target):
        "\(path) overlaps \(target), where skills are linked. A source has to live elsewhere."
      case .alreadyASource(let name): "That folder is already the source '\(name)'."
      case .overlapsSource(let path, let name):
        "\(path) is inside the source '\(name)', or contains it. Add one or the other."
      case .unknownSource(let name): "There is no source named '\(name)'."
      case .unknownSkill(let id): "There is no skill '\(id)'."
      case .unknownTarget(let id): "There is no skills folder '\(id)'."
      case .notACollision(let name): "'\(name)' is not in the way of a skill Bastion wants to link."
      case .linkingOff:
        "Linking is off in this build. Launch with -reconcileSkills YES to turn it on."
      }
    }
  }

  private let fs: SkillFileSystem = LocalSkillFileSystem()
  private var sourcesURL: URL { AppSupport.directory.appendingPathComponent("skill-sources.json") }
  private var skillsURL: URL { AppSupport.directory.appendingPathComponent("skills.json") }
  private var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

  init() { load() }

  // MARK: - Persistence

  func load() {
    // The fixture, never the files or the disk: skill names and paths carry a
    // client's name as readily as folder names do.
    if DemoSeed.isEnabled {
      sources = DemoSeed.skillSources
      catalog = DemoSeed.skills
      available = Set(sources.map(\.name))
      targets = DemoSeed.skillTargets
      choices = DemoSeed.skillChoices
      defaultTargets = []
      accountSkills = DemoSeed.accountSkills
      desired = SkillLinks.desired(
        skills: catalog, choices: choices, scopes: [:], resolved: { _ in [] }, targets: targets)
      return
    }
    unreadable = nil
    switch StoreFile.load([SkillSource].self, from: sourcesURL) {
    case .decoded(let decoded): sources = decoded
    case .absent: sources = []
    case .unreadable(let problem):
      sources = []
      unreadable = problem
      hostLog("skills", .error, problem.localizedDescription)
    }
    let selection: Selection
    switch StoreFile.load(Selection.self, from: skillsURL) {
    case .decoded(let decoded): selection = decoded
    case .absent: selection = Selection()
    case .unreadable(let problem):
      selection = Selection()
      unreadable = unreadable ?? problem
      hostLog("skills", .error, problem.localizedDescription)
    }
    choices = selection.choices.mapValues { Set($0.targets) }
    defaultTargets = Set(selection.defaultTargets ?? [])
    defaultKnown = selection.defaultTargets != nil
    needsDefault = selection.overrides != true
    repositoryLinks = selection.repositoryLinks.mapValues(Set.init).filter { !$0.value.isEmpty }
    knownTargets = selection.knownTargets.map(Set.init)
    refresh()
    migrateToDefault()
  }

  /// Choices from before 1.46 become a default and overrides that link the
  /// same, once the catalog says which skills can follow a default. Not while
  /// a file is unreadable: there is nothing trustworthy to migrate.
  private func migrateToDefault() {
    guard needsDefault, unreadable == nil else { return }
    needsDefault = false
    let (fallback, overrides) = SkillLinks.migrated(
      choices: choices, eligible: Set(followingIDs()))
    guard let fallback else { return }
    defaultTargets = fallback
    defaultKnown = true
    choices = overrides
    hostLog(
      "skills", .info,
      "skills now follow one default (\(fallback.sorted().joined(separator: ", "))); "
        + "\(overrides.count) keep their own folders")
    refresh()
  }

  func save() throws {
    if DemoSeed.isEnabled { return }
    if let unreadable { throw unreadable }
    AppSupport.ensureDirectory()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let selection = Selection(
      choices: choices.mapValues { .init(targets: $0.sorted()) },
      defaultTargets: defaultKnown ? defaultTargets.sorted() : nil,
      overrides: needsDefault ? nil : true,
      repositoryLinks: repositoryLinks.mapValues { $0.sorted() },
      knownTargets: knownTargets?.sorted())
    for (data, url) in [
      (try encoder.encode(sources), sourcesURL), (try encoder.encode(selection), skillsURL),
    ] {
      try data.write(to: url, options: .atomic)
      // After every write: `.atomic` replaces the file.
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    // One save writes both files, so all three kinds are looked at.
    SyncHooks.didSave(.skillSource)
  }

  // MARK: - Reading

  /// Re-read sources and discover targets. Writes nothing.
  func refresh() {
    guard !DemoSeed.isEnabled else { return }
    let found = SkillCatalog.catalog(sources, fs: fs)
    catalog = found.skills
    available = found.available
    targets = SkillLinks.globalTargets(home: home, claude: claudeDirectories, fs: fs)
    let all: [SkillTarget]
    (all, desired, plan) = planned(
      sources: sources, catalog: catalog, available: available, overrides: choices,
      workspaceScopes: WorkspaceStore.shared.skillScopes)
    repositoryTargets = all.filter { $0.projectKey != nil }
    let synced = home + "/.claude/skills/synced"
    accountSkills = Set(
      fs.children(synced).filter { !$0.hasPrefix(".") && fs.isDirectory(synced + "/" + $0) })
  }

  func isOn(_ skillID: String, _ targetID: String) -> Bool {
    (choices[skillID] ?? defaultTargets).contains(targetID)
  }

  func targets(of skillID: String) -> [String] { (choices[skillID] ?? defaultTargets).sorted() }

  /// Whether a skill is linked into folders of its own rather than the default.
  func overrides(_ skillID: String) -> Bool { choices[skillID] != nil }

  func isDefault(_ targetID: String) -> Bool { defaultTargets.contains(targetID) }

  /// The skills that follow the default unless they override it: those of a
  /// source without folders, not scoped to a workspace.
  func followingIDs() -> [String] {
    let folderScoped = Set(sources.filter { !$0.folders.isEmpty }.map(\.name))
    let scoped = Set(WorkspaceStore.shared.skillScopes.values.joined())
    return catalog.filter { !folderScoped.contains($0.source) && !scoped.contains($0.id) }
      .map(\.id)
  }

  /// Characters of every description linked into one target: each is loaded
  /// into every session that reads the folder.
  func descriptionCharacters(in targetID: String) -> Int {
    (desired.links[targetID] ?? [:]).values.reduce(0) { $0 + $1.description.count }
  }

  // MARK: - Editing

  /// Toggles one target. Only `targetID` is checked: toggling ON an id that
  /// does not resolve throws `unknownTarget`, which `update_skill` relies on.
  ///
  /// Every other stored id is kept, including one this Mac cannot resolve: a
  /// Claude profile folder removed since, or, with sync, a target on another
  /// Mac, where dropping it would unlink the skill. A vanished id still never
  /// blocks a toggle, because it is not checked; the reconcile links nothing
  /// for it.
  func set(_ skillID: String, target targetID: String, on: Bool) throws {
    guard catalog.contains(where: { $0.id == skillID }) else {
      throw StoreError.unknownSkill(skillID)
    }
    let primary = primaryTargetIDs()
    if on, primary[targetID] == nil { throw StoreError.unknownTarget(targetID) }
    let next = SkillLinks.toggled(
      choices[skillID] ?? defaultTargets, target: targetID, on: on, primary: primary)
    choices[skillID] = SkillLinks.override(next, default: defaultTargets)
    try save()
    reconcile()
  }

  /// The folders one skill is linked into, as an override of the default.
  /// Nil drops the override, so the skill follows the default again.
  func setTargets(_ skillID: String, _ ids: Set<String>?) throws {
    guard catalog.contains(where: { $0.id == skillID }) || choices[skillID] != nil else {
      throw StoreError.unknownSkill(skillID)
    }
    if let ids {
      let resolved = try resolvedTargets(ids)
      choices[skillID] = SkillLinks.override(resolved, default: defaultTargets)
    } else {
      choices[skillID] = nil
    }
    try save()
    reconcile()
  }

  /// Toggles one folder of the default. Same rules as `set`.
  func setDefault(target targetID: String, on: Bool) throws {
    let primary = primaryTargetIDs()
    if on, primary[targetID] == nil { throw StoreError.unknownTarget(targetID) }
    try replaceDefault(
      SkillLinks.toggled(defaultTargets, target: targetID, on: on, primary: primary))
  }

  func setDefault(_ ids: Set<String>) throws {
    try replaceDefault(try resolvedTargets(ids))
  }

  private func replaceDefault(_ next: Set<String>) throws {
    defaultTargets = next
    defaultKnown = true
    choices = SkillLinks.pruned(choices, default: next)
    try save()
    reconcile()
  }

  private func resolvedTargets(_ ids: Set<String>) throws -> Set<String> {
    let primary = primaryTargetIDs()
    if let unknown = ids.first(where: { primary[$0] == nil }) {
      throw StoreError.unknownTarget(unknown)
    }
    return Set(ids.compactMap { primary[$0] })
  }

  /// What adding a folder as a source would do, seeded from the links that
  /// already point into it. Nothing is saved until `commit`.
  ///
  /// `folders` scopes every skill of the new source to the repositories they
  /// resolve to (see `SkillSource.folders`). Such a source is not seeded: its
  /// skills belong where the folders say, so a global link found to one of
  /// them is a link the reconcile removes, not a choice to keep.
  ///
  /// `name` replaces the one made from the folder's name, which for a folder
  /// called `skills` says nothing; it becomes the first half of every skill
  /// id in the source.
  func preview(adding path: String, name: String? = nil, folders: [String] = []) throws
    -> Preview
  {
    let expanded = (path as NSString).expandingTildeInPath
    guard fs.isDirectory(expanded) else { throw StoreError.notAFolder(expanded) }
    // First: every check below is about a NEW source, and an existing one
    // must still reach `setFolders` — even one whose own folders now hold a
    // target inside it, which `overlapsTarget` would refuse.
    let candidate = fs.canonical(expanded)
    if let existing = sources.first(where: { !$0.retired && fs.canonical($0.path) == candidate }) {
      throw StoreError.alreadyASource(existing.name)
    }
    if let name {
      guard SkillCatalog.isValidSourceName(name) else {
        throw StoreError.invalidSourceName(name)
      }
    }
    let folders = try Self.checkedFolders(folders, fs: fs)
    let workspaces = WorkspaceStore.shared
    let repositoryTargets = SkillLinks.projectTargets(
      keys: projectKeys(
        scoping(sources: sources, catalog: catalog, workspaceScopes: workspaces.skillScopes)),
      fs: fs)
    let allExistingTargets = SkillLinks.combined(
      global: targets, project: repositoryTargets, fs: fs)
    if let target = SkillLinks.overlap(path: expanded, targets: allExistingTargets, fs: fs) {
      throw StoreError.overlapsTarget(expanded, target.path)
    }
    // One inside another would claim the same links twice over, and a link
    // into the inner one is a skill slot of only one of them.
    if let existing = sources.first(where: { source in
      let root = fs.canonical(source.path)
      return !source.retired
        && (SkillLinks.inside(candidate, root) || SkillLinks.inside(root, candidate))
    }) {
      throw StoreError.overlapsSource(expanded, existing.name)
    }
    if let name, sources.contains(where: { $0.name == name }) {
      throw StoreError.sourceNameTaken(name)
    }
    let source = SkillSource(
      name: name
        ?? SkillCatalog.defaultSourceName(for: expanded, taken: Set(sources.map(\.name))),
      path: expanded, kind: SkillCatalog.kind(of: expanded, fs: fs), folders: folders)
    let skills = SkillCatalog.skills(in: source, fs: fs) ?? []
    // Global targets only, deliberately, and not `allExistingTargets`: `seed`
    // records a choice for every target in its list that already holds a
    // link. Passing repository targets here would turn a link found only in
    // a repository into a stored `project:…` choice instead of a workspace
    // scope, which is never a target `setTargets` accepts — the skill would
    // stay unscoped, and every toggle on it would throw `unknownTarget`.
    let seeded = SkillLinks.seed(
      skills: folders.isEmpty ? skills : [], targets: targets,
      workspaces: workspaces.workspaces.map(\.name),
      resolved: { name in
        workspaces.workspaces.first { $0.name == name }.map(workspaces.resolvedKeys) ?? []
      }, fs: fs)

    var nextScopes = workspaces.skillScopes
    for (name, ids) in seeded.scopes {
      nextScopes[name] = Array(Set(nextScopes[name] ?? []).union(ids)).sorted()
    }
    // The new skills follow the default. One already linked into a folder
    // the default leaves out keeps that link, through an override.
    var overrides: [String: Set<String>] = [:]
    for (id, linked) in seeded.choices {
      if let wanted = SkillLinks.override(
        defaultTargets.union(linked), default: defaultTargets)
      {
        overrides[id] = wanted
      }
    }
    let nextSources = sources + [source]
    let found = SkillCatalog.catalog(nextSources, fs: fs)
    let (_, _, plan) = planned(
      sources: nextSources, catalog: found.skills, available: found.available,
      overrides: choices.merging(overrides) { $1 }, workspaceScopes: nextScopes)
    return Preview(
      source: source, skills: skills, choices: overrides, scopes: seeded.scopes, plan: plan)
  }

  func commit(_ preview: Preview) throws {
    sources.append(preview.source)
    choices.merge(preview.choices) { $1 }
    try save()
    if preview.scopes.isEmpty {
      reconcile()
    } else {
      // Saves the workspaces and rewires, and rewire reconciles.
      try WorkspaceStore.shared.addSkills(preview.scopes)
    }
  }

  func removeSource(named name: String) throws {
    guard let index = sources.firstIndex(where: { $0.name == name && !$0.retired }) else {
      throw StoreError.unknownSource(name)
    }
    sources[index].retired = true
    try save()
    reconcile()
  }

  /// Replace the folders a source's skills are scoped to. Empty makes it an
  /// ordinary source again, its skills back to their choices and workspaces.
  func setFolders(_ name: String, _ folders: [String]) throws {
    guard let index = sources.firstIndex(where: { $0.name == name && !$0.retired }) else {
      throw StoreError.unknownSource(name)
    }
    let checked = try Self.checkedFolders(folders, fs: fs)
    guard checked != sources[index].folders else { return }
    sources[index].folders = checked
    try save()
    reconcile()
  }

  /// Folders as stored: tilde expanded, standardised, each an existing
  /// folder, duplicates dropped, in the order given.
  private static func checkedFolders(_ folders: [String], fs: SkillFileSystem) throws -> [String] {
    var out: [String] = []
    for folder in folders {
      let path = ((folder as NSString).expandingTildeInPath as NSString).standardizingPath
      guard path.hasPrefix("/"), fs.isDirectory(path) else { throw StoreError.notAFolder(path) }
      if !out.contains(path) { out.append(path) }
    }
    return out
  }

  func move(_ name: String, by offset: Int) throws {
    guard let index = sources.firstIndex(where: { $0.name == name }) else {
      throw StoreError.unknownSource(name)
    }
    let destination = min(max(index + offset, 0), sources.count - 1)
    guard destination != index else { return }
    sources.swapAt(index, destination)
    try save()
    reconcile()
  }

  /// "Overwrite anyway": the foreign entry goes to the Trash and the skill is
  /// linked in its place.
  func overwrite(target targetID: String, name: String) throws {
    // First, and unconditionally: a Debug build with linking off must never
    // reach `SkillLinker.trash` below, even though `plan` (refreshed by
    // `reconcile`'s early-return path) can still show a real collision.
    guard Self.reconciles else { throw StoreError.linkingOff }
    // `allTargets` holds the repository targets as well as the global ones,
    // so a collision in a repository's `.claude/skills` is found here too.
    guard plan.reports[targetID]?.collisions.contains(name) == true,
      let target = allTargets().first(where: { $0.id == targetID })
    else { throw StoreError.notACollision(name) }
    let path = (target.path as NSString).appendingPathComponent(name)
    try SkillLinker.trash(path)
    hostLog("skills", .info, "moved \(path) to the Trash to link a skill in its place")
    reconcile()
  }

  func exportZIP(_ skill: Skill, to url: URL) throws {
    // Zipped from a staged copy without hidden entries — see `SkillExport`.
    let staging = FileManager.default.temporaryDirectory
      .appendingPathComponent("bastion-export-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: staging) }
    let folder = try SkillExport.stage(skill.path, in: staging).path
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-c", "-k", "--keepParent", folder, url.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
    }
  }

  // MARK: - Reconcile

  /// Whether this instance may create, relink or remove symlinks in the real
  /// skills folders.
  ///
  /// Shaped exactly like `ClientWiring.autoWires`, and for the same reason: a
  /// Debug build shares every real skills folder — `~/.claude/skills`,
  /// `~/.agents/skills`, and every repository's `.claude/skills` and
  /// `.agents/skills` — with the installed Release app. Two instances
  /// reconciling the same folders from different selections would unlink and
  /// relink each other's links, and removing a source in one would delete
  /// links the other made and still wants.
  ///
  /// Release on, Debug off, `-reconcileSkills YES` to turn it back on for a
  /// developer exercising the path deliberately.
  nonisolated static var reconciles: Bool {
    // Not `as? Bool`: a launch argument arrives as the string "YES", which
    // that cast turns into nil. `bool(forKey:)` reads YES/NO/true/false/1/0.
    if UserDefaults.standard.object(forKey: "reconcileSkills") != nil {
      return UserDefaults.standard.bool(forKey: "reconcileSkills")
    }
    #if DEBUG
      return false
    #else
      return true
    #endif
  }

  func reconcile() {
    guard !DemoSeed.isEnabled, !sources.isEmpty else {
      failures = []
      return
    }
    // Workspaces too: they decide which repositories a scoped skill lands in,
    // and read as empty they would move every scoped link to the global
    // folders.
    if let problem = unreadable ?? WorkspaceStore.shared.unreadable {
      hostLog("skills", .error, "not reconciling: \(problem.localizedDescription)")
      refresh()
      failures = []
      return
    }
    guard Self.reconciles else {
      // Refreshed so the pane still shows the plan; nothing below this line
      // runs, so nothing is written to a real skills folder or exclude file
      // from this instance. See `reconciles`.
      refresh()
      failures = []
      return
    }
    refresh()
    if seedNewTargets() { refresh() }
    let all = allTargets()
    failures = SkillLinker.apply(plan.actions, targets: all)
    for action in plan.actions
    where !failures.contains(where: { $0.target == action.target && $0.name == action.name }) {
      hostLog("skills", .info, action.summary)
    }
    for failure in failures {
      hostLog("skills", .error, "\(failure.target) \(failure.name): \(failure.message)")
    }

    // In memory first, and never reloaded from disk: if `save` below fails,
    // the names made this pass stay here and the next successful save of
    // either file writes them.
    repositoryLinks = SkillLinks.nextLedger(
      targets: all, desired: desired, ledger: repositoryLinks, sources: sources, fs: fs)
    for key in SkillLinks.repositoryKeys(all) {
      let entries = SkillLinks.projectExcludeEntries(
        key: key, targets: all, ledger: repositoryLinks, sources: sources, fs: fs)
      if let failure = SkillLinker.writeExclude(key: key, entries: entries, fs: fs) {
        // Filed under a target covering the repository, so a section in the
        // pane shows it; the bare key matches no section.
        let target = all.first { SkillLinks.covers($0, key: key) }?.id ?? failure.target
        failures.append(.init(target: target, name: failure.name, message: failure.message))
        hostLog("skills", .error, "\(key): \(failure.message)")
      }
    }
    let retiredInUse = SkillLinks.retiredStillLinked(
      targets: all, sources: sources, ledger: repositoryLinks, fs: fs)
    sources.removeAll { $0.retired && !retiredInUse.contains($0.name) }
    do { try save() } catch { hostLog("skills", .error, "could not save: \(error)") }
    // What is left after applying: collisions, foreign entries, refusals.
    refresh()
  }

  // MARK: - Private

  /// Keeps every link already in a global folder no reconcile here has
  /// planned for, then records every folder as known: the folder joins the
  /// default when it holds most of the skills following it, and otherwise the
  /// skills it holds keep it as overrides (`SkillLinks.adopting`). Skills
  /// scoped to folders or a workspace are left out: their links in a global
  /// folder are unwanted whatever the folder. Whether anything changed.
  private func seedNewTargets() -> Bool {
    let fresh = targets.filter { target in
      !([target.id] + target.aliases).contains { knownTargets?.contains($0) == true }
    }
    knownTargets = (knownTargets ?? []).union(targets.flatMap { [$0.id] + $0.aliases })
    guard !fresh.isEmpty else { return false }
    let following = followingIDs()
    let ids = Set(following)
    let seeded = SkillLinks.seed(
      skills: catalog.filter { ids.contains($0.id) }, targets: fresh, workspaces: [],
      resolved: { _ in [] }, fs: fs)
    guard !seeded.choices.isEmpty else { return false }
    let adopted = SkillLinks.adopting(
      seeded: seeded.choices, overrides: choices, default: defaultTargets,
      followers: following.filter { choices[$0] == nil })
    let joined = adopted.default.subtracting(defaultTargets)
    if !joined.isEmpty { defaultKnown = true }
    defaultTargets = adopted.default
    choices = adopted.overrides
    hostLog(
      "skills", .info,
      "kept the links already in \(fresh.map(\.path).joined(separator: ", "))"
        + (joined.isEmpty ? "" : "; \(joined.sorted().joined(separator: ", ")) joins the default"))
    return true
  }

  /// Every id a stored choice can resolve through: a target's own id, plus
  /// every alias that lands on the same folder — the shape `setTargets` and
  /// `set` both need to tell a live target from a vanished one.
  private func primaryTargetIDs() -> [String: String] {
    var primary: [String: String] = [:]
    for target in targets {
      primary[target.id] = target.id
      for alias in target.aliases { primary[alias] = target.id }
    }
    return primary
  }

  private var claudeDirectories: [SkillLinks.ClaudeDirectory] {
    [.init(id: ClaudeProfiles.family, label: "Claude Code", directory: home + "/.claude")]
      + ClientWiring.discoveredProfiles.map {
        .init(id: $0.id, label: $0.displayName, directory: $0.directory.path)
      }
  }

  /// Every scope a skill can be in, by name, and the repositories each
  /// resolves to: the workspaces with skills, and one scope per source with
  /// `folders`, named `source:<name>`, which no workspace name can be.
  private struct Scoping {
    var scopes: [String: [String]]
    var resolve: (String) -> Set<String>
  }

  static func sourceScopeName(_ source: String) -> String { "source:\(source)" }

  private func scoping(
    sources: [SkillSource], catalog: [Skill], workspaceScopes: [String: [String]]
  ) -> Scoping {
    var scopes = workspaceScopes
    var keys: [String: Set<String>] = [:]
    for source in sources where !source.retired && !source.folders.isEmpty {
      let name = Self.sourceScopeName(source.name)
      scopes[name] = catalog.filter { $0.source == source.name }.map(\.id)
      // Resolved here, on every plan, rather than cached: a clone under the
      // folders since the last plan is then linked by the next reconcile.
      keys[name] = WorkspaceScope.projectKeys(for: source.folders, fs: fs)
    }
    let store = WorkspaceStore.shared
    return Scoping(scopes: scopes) { name in
      keys[name] ?? store.workspaces.first { $0.name == name }.map(store.resolvedKeys) ?? []
    }
  }

  /// Every repository this reconcile looks in: those a scope with skills
  /// resolves to now, and those holding a link in the ledger. The second half
  /// is what cleans up after a folder leaves a workspace.
  private func projectKeys(_ scoping: Scoping) -> Set<String> {
    var keys = Set(repositoryLinks.keys.compactMap(SkillLinks.projectKey(fromTargetID:)))
    for (name, skills) in scoping.scopes where !skills.isEmpty {
      keys.formUnion(scoping.resolve(name))
    }
    return keys
  }

  private func allTargets() -> [SkillTarget] {
    SkillLinks.combined(
      global: targets,
      project: SkillLinks.projectTargets(
        keys: projectKeys(
          scoping(
            sources: sources, catalog: catalog,
            workspaceScopes: WorkspaceStore.shared.skillScopes)), fs: fs),
      fs: fs)
  }

  private func planned(
    sources: [SkillSource], catalog: [Skill], available: Set<String>,
    overrides: [String: Set<String>], workspaceScopes: [String: [String]]
  ) -> ([SkillTarget], SkillLinks.Desired, SkillLinks.Plan) {
    // Scoped skills are in `scopes`, which `desired` reads before choices.
    let choices = SkillLinks.effective(
      ids: catalog.map(\.id), overrides: overrides, default: defaultTargets)
    let scoping = scoping(sources: sources, catalog: catalog, workspaceScopes: workspaceScopes)
    let all = SkillLinks.combined(
      global: targets,
      project: SkillLinks.projectTargets(keys: projectKeys(scoping), fs: fs),
      fs: fs)
    let desired = SkillLinks.desired(
      skills: catalog, choices: choices, scopes: scoping.scopes, resolved: scoping.resolve,
      targets: all)
    let plan = SkillLinks.plan(
      targets: all, desired: desired, sources: sources, available: available,
      ledger: repositoryLinks, fs: fs)
    return (all, desired, plan)
  }
}

// MARK: - Sync

/// Sources, their order, the default and the overrides travel. `repositoryLinks` does not:
/// it records the links Bastion made in a repository on THIS Mac, which is
/// what entitles the reconcile to relink or remove them, and synced it would
/// let another Mac remove a same-named link it never made. Each Mac's
/// reconcile makes and records its own, from the workspaces' skill lists.
extension SkillStore: SyncedStore {
  /// The id of the one order entity.
  static let orderID = "skillsources"

  func syncFile(_ kind: ConfigSync.Kind) -> URL { kind == .skillChoice ? skillsURL : sourcesURL }
  var syncUnreadable: Bool { unreadable != nil }

  func syncKnownFields(_ kind: ConfigSync.Kind) -> Set<String> {
    switch kind {
    case .skillSource: ["name", "path", "kind", "retired", "folders"]
    case .order: ["names"]
    default: ["targets"]
    }
  }

  private struct Order: Codable { var names: [String] }
  private struct Choice: Codable { var targets: [String] }

  func syncEntities(_ kind: ConfigSync.Kind) -> [String: JSONValue] {
    var out: [String: JSONValue] = [:]
    switch kind {
    case .skillSource:
      for source in sources {
        var travelling = source
        travelling.path = SyncProjection.homeRelative(source.path, home: home)
        travelling.folders = source.folders.map { SyncProjection.homeRelative($0, home: home) }
        out[source.name] = try? JSONValue(encoding: travelling)
      }
    case .order:
      if !sources.isEmpty {
        out[Self.orderID] = try? JSONValue(encoding: Order(names: sources.map(\.name)))
      }
    default:
      for (skill, targets) in choices {
        out[skill] = try? JSONValue(encoding: Choice(targets: targets.sorted()))
      }
      // Not before a default is set: an empty one pushed then would reach
      // the other Macs as every skill switched off.
      if !needsDefault, defaultKnown {
        out[SkillLinks.defaultChoiceID] = try? JSONValue(
          encoding: Choice(targets: defaultTargets.sorted()))
      }
    }
    return out
  }

  func applySynced(_ kind: ConfigSync.Kind, _ envelopes: [ConfigSync.Envelope]) -> Set<String> {
    guard !envelopes.isEmpty else { return [] }
    // Written straight into the lists rather than through `commit` or
    // `setTargets`: those check folders and skills against this Mac's disk,
    // and a source whose folder is missing here is kept and listed as
    // unavailable rather than refused. The reconcile below links only what
    // resolves.
    var held = Set<String>()
    // The default first: an incoming override is told from a skill following
    // the default by comparing it with the default it arrived with.
    let ordered = envelopes.sorted { a, b in
      (a.id == SkillLinks.defaultChoiceID ? 0 : 1) < (b.id == SkillLinks.defaultChoiceID ? 0 : 1)
    }
    for envelope in ordered {
      do {
        switch kind {
        case .skillSource: try applySource(envelope)
        case .order: try applyOrder(envelope)
        default: try applyChoice(envelope)
        }
      } catch {
        held.insert(envelope.id)
        hostLog(
          "sync", .error,
          "kept \(kind.rawValue) '\(envelope.id)' from \(envelope.from) aside: "
            + error.localizedDescription)
      }
    }
    do {
      try save()
    } catch {
      hostLog("sync", .error, "could not save skills: \(error.localizedDescription)")
      return Set(envelopes.map(\.id))
    }
    reconcile()
    return held
  }

  private func applySource(_ envelope: ConfigSync.Envelope) throws {
    let index = sources.firstIndex { $0.name == envelope.id }
    guard let entity = envelope.entity, !envelope.deleted else {
      // Retired rather than dropped, as a removal here does, so the links it
      // made are recognised and removed before the row goes.
      if let index { sources[index].retired = true }
      return
    }
    var source = try entity.decode(SkillSource.self)
    guard source.name == envelope.id, SkillCatalog.isValidSourceName(source.name) else {
      throw StoreError.unknownSource(source.name)
    }
    source.path = SyncProjection.expandingHome(source.path, home: home)
    source.folders = source.folders.map { SyncProjection.expandingHome($0, home: home) }
    if let index {
      sources[index] = source
    } else {
      sources = SkillLinks.inserting(source, into: sources, order: agreedOrder)
    }
  }

  private func applyOrder(_ envelope: ConfigSync.Envelope) throws {
    guard let entity = envelope.entity, !envelope.deleted else { return }
    let names = try entity.decode(Order.self).names
    agreedOrder = names
    let rank = Dictionary(
      names.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    // Stable: a source the order does not name keeps its place after the rest.
    sources = sources.enumerated().sorted { a, b in
      (rank[a.element.name] ?? names.count + a.offset)
        < (rank[b.element.name] ?? names.count + b.offset)
    }.map(\.element)
  }

  private func applyChoice(_ envelope: ConfigSync.Envelope) throws {
    let targets = try envelope.entity.map { Set(try $0.decode(Choice.self).targets) }
    if envelope.id == SkillLinks.defaultChoiceID {
      guard let targets, !envelope.deleted else { return }
      defaultTargets = targets
      defaultKnown = true
      choices = SkillLinks.pruned(choices, default: targets)
      return
    }
    // Version 1, from a Mac before 1.46: no choice there meant off.
    let legacy = envelope.v < ConfigSync.Kind.skillChoice.version
    guard let targets, !envelope.deleted else {
      choices[envelope.id] = legacy ? [] : nil
      return
    }
    // As it arrived, even when it equals the default here: stored otherwise,
    // this Mac and the one that wrote it would differ with nothing left in
    // the cloud to bring them together.
    choices[envelope.id] = targets
  }
}

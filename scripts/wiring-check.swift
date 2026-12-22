import Foundation

// The file I/O and the Codex TOML splice are swift-mcp-kit's, built by `make
// kit-wiring-module` with testing on, so the scanner's spans and anchor can be checked.
@testable import MCPKitWiring

/// Asserts the properties `ClientWiringMerge` promises about somebody else's
/// config file.
///
/// A standalone `swiftc` binary rather than an XCTest bundle: the Xcode project
/// has two synchronized-group targets and no test target, so adding one means
/// hand-editing project.pbxproj — a bigger and riskier diff than the code under
/// test. Compiling one file with the checks beside it is the cheaper trade, and
/// it is what cupertino does for the same reason.
///
/// The fixtures are shaped like the real files. `~/.claude.json` here holds
/// nine global servers and ninety-eight project blocks; Claude Desktop's config
/// carries `coworkUserFilesPath` and `preferences` beside its entries. Every
/// check below is ultimately the same question: after Bastion writes one key,
/// is everything else byte-identical?
///
/// Run with `make wiring-check`.
@main
struct WiringCheck {
  static var failures = 0
  static var checks = 0

  static func check(_ label: String, _ condition: @autoclosure () -> Bool) {
    checks += 1
    if condition() {
      print("  ok   \(label)")
    } else {
      print("  FAIL \(label)")
      failures += 1
    }
  }

  static let port = 8720
  static let bridge = "/Applications/Bastion.app" + ClientWiringMerge.bridgeSuffix

  static let servers = [
    (id: "shopify", label: "Shopify"),
    (id: "keycloak", label: "Keycloak"),
    (id: "stripe", label: "Stripe"),
  ]

  static func httpReach(_ id: String, profile: String = "prod", port: Int = port)
    -> ClientWiringMerge.Reach
  {
    .http(url: "http://127.0.0.1:\(port)/s/\(profile)/\(id)")
  }

  static func bridgeReach(_ id: String, profile: String = "prod", command: String = bridge)
    -> ClientWiringMerge.Reach
  {
    .bridge(command: command, args: ["--profile=\(profile)", "--server=\(id)"])
  }

  static func entry(_ reach: ClientWiringMerge.Reach, token: String = "tok") -> [String: Any] {
    switch reach {
    case .http(let url):
      return [
        "type": "http", "url": url,
        "headers": ["Authorization": "Bearer \(token)"],
      ]
    case .bridge(let command, let args):
      return [
        "command": command, "args": args,
        "env": ["BASTION_TOKEN": token],
      ]
    }
  }

  /// The prefix defaults to what Bastion used to hard-code, so the checks
  /// written against it still say what they said. It is a parameter because it
  /// is a setting now, and the unprefixed case is the new default.
  static func entries(prefix: String = "bastion-", _ reach: (String) -> ClientWiringMerge.Reach)
    -> [String: [String: Any]]
  {
    Dictionary(uniqueKeysWithValues: servers.map { ("\(prefix)\($0.id)", entry(reach($0.id))) })
  }

  static func expected(prefix: String = "bastion-", _ reach: (String) -> ClientWiringMerge.Reach)
    -> [(key: String, reach: ClientWiringMerge.Reach, label: String)]
  {
    servers.map { (key: "\(prefix)\($0.id)", reach: reach($0.id), label: $0.label) }
  }

  static func main() {
    // Given real config paths, prove the merge against those files rather than
    // fixtures. Read-only: the file is parsed, merged in memory, and compared.
    // Synthetic fixtures can only test the shapes somebody thought of, and the
    // interesting ones here — ninety-eight project blocks, a `preferences`
    // object, an `inputs` key — are shapes nobody would have invented.
    let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
    if !paths.isEmpty {
      for path in paths {
        let url = URL(fileURLWithPath: path)
        // A client's format is a fact about its path here, as it is in
        // `ClientWiring.all`.
        if url.pathExtension == "toml" {
          realTOMLFileSurvives(url)
        } else if url.lastPathComponent == "settings.json" {
          realSettingsSurvive(url)
        } else {
          realFileSurvives(url)
        }
      }
      print("\n\(checks - failures)/\(checks) passed")
      exit(failures > 0 ? 1 : 0)
    }

    unrelatedKeysSurvive()
    bothTransportsRoundTrip()
    rewireKeepsTheUsersOwnSettings()
    aSymlinkedConfigIsWrittenThrough()
    anEmptyReadIsReadAgain()
    isOursIsNarrow()
    targetReadsBothShapes()
    renamedKeysMigrateOnlyWhenOurs()
    retiredProfileEntryIsRemoved()
    withheldProfiles()
    renamedProfileLeavesOneEntry()
    jsonWriteIsIdempotent()
    prefixChangeLeavesOneEntry()
    collisionsAreNamedNotOverwritten()
    staleIsDecidedByWhereItPoints()
    incompleteVersusNotConfigured()
    unwiringRemovesOnlyOurs()
    nonObjectJSONRefused()
    backupAndNoLitter()
    projectScopeIsIsolated()
    perEntryStateAgreesWithAudit()
    foreignEntriesAreEverythingNotOurs()
    removingTakesExactlyOneKey()
    staleEntriesAreOnlyOrphansOfOurs()
    staleWriteIsRefused()

    tomlScannerFindsEveryServer()
    tomlScannerIsNotFooledByProse()
    tomlValuesDegradeRatherThanLie()
    tomlNamesWhatItCannotParse()
    tomlRefusesShapesItCannotSplice()
    tomlRewireKeepsTheUsersOwnSettings()
    tomlSpliceLeavesEveryOtherByteAlone()
    tomlKeepsComments()
    tomlWireIsIdempotent()
    tomlInsertionPointAndBlankLines()
    tomlRendersOnlyOurOwnShape()
    tomlNeverRewritesAHandWrittenEntry()
    tomlDuplicateKeyIsImpossible()
    tomlBackupAtomicityAndMode()
    tomlStaleWriteIsRefused()
    spliceLeavesEveryOtherByteAlone()
    spliceRoundTrips()
    spliceReplacesOnlyTheValue()
    spliceIntoEmptyShapes()
    spliceKeepsCRLF()
    spliceRefusesWhatItCannotRoundTrip()
    spliceRewriteOnDisk()
    lockdownPlanIsBastionPlusTheConfig()
    lockdownRecognisesItsOwnPattern()
    lockdownStateTable()
    lockdownRefreshesOnlyWhenStale()
    lockdownEnablingAndDisabling()
    lockdownRecordRoundTrips()
    lockdownSplicesIntoARealShape()

    workspaceResolution()
    workspaceChangeFilter()
    workspaceAssignments()
    workspaceProfileRename()
    workspaceAlsoGlobal()
    projectReconcile()
    projectFilesTOMLPlan()
    projectFilesPluginPlan()
    projectFilesOnDisk()
    projectFilesWorktreesAndExcludes()
    projectFilesTrust()

    mainPaneRawValues()
    workspaceSidebarSections()
    sidebarSearch()
    workspaceMoves()
    collapsedServerSections()
    sidebarSelection()
    sidebarDropTargeting()
    workspaceScoping()

    print("\n\(checks - failures)/\(checks) passed")
    if failures > 0 { exit(1) }
  }

  // MARK: - Against a real file

  /// Deep structural equality, so "unchanged" means unchanged rather than
  /// "still has a value under that key".
  /// `target(of:)` flattened, for asking whether two entries reach the same
  /// place under different names. `ClientWiringMerge` keeps its own private
  /// copy of this; it is two lines and not worth widening that file's surface.
  static func endpoint(_ entry: Any?) -> String? {
    ClientWiringMerge.target(of: entry).map { "\($0.profile)/\($0.server)" }
  }

  static func deepEqual(_ a: Any?, _ b: Any?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case (let x as [String: Any], let y as [String: Any]):
      return x.count == y.count && x.allSatisfy { deepEqual($0.value, y[$0.key]) }
    case (let x as [Any], let y as [Any]):
      return x.count == y.count && zip(x, y).allSatisfy { deepEqual($0, $1) }
    case (is NSNull, is NSNull): return true
    case (let x as NSObject, let y as NSObject): return x.isEqual(y)
    default: return false
    }
  }

  static func realFileSurvives(_ url: URL) {
    print("\n\(url.path)")
    guard let before = try? WiringFile.readJSON(url) else {
      return check("reads as a JSON object", false)
    }

    let rootKey = before["servers"] != nil && before["mcpServers"] == nil ? "servers" : "mcpServers"
    let originalServers = before[rootKey] as? [String: Any] ?? [:]
    let ours = Set(originalServers.filter { ClientWiringMerge.isOurs($0.value) }.keys)

    let written = entries { httpReach($0) }
    let after = ClientWiringMerge.merged(into: before, rootKey: rootKey, entries: written)

    // Every top-level key except the servers object comes back identical.
    var topLevelIntact = true
    for (key, value) in before where key != rootKey {
      if !deepEqual(value, after[key]) { topLevelIntact = false }
    }
    check(
      "every other top-level key is byte-identical (\(before.count - 1) of them)", topLevelIntact)

    let afterServers = after[rootKey] as? [String: Any] ?? [:]
    var untouched = true
    var examined = 0
    for (key, value) in originalServers where !ours.contains(key) {
      examined += 1
      if !deepEqual(value, afterServers[key]) { untouched = false }
    }
    check("all \(examined) pre-existing `\(rootKey)` entries are unchanged", untouched)
    check("our entries were added", servers.allSatisfy { afterServers["bastion-\($0.id)"] != nil })
    // What `merged` promises: add the keys that were not there, overwrite the
    // ones that were, and remove exactly the entries of OURS that the new ones
    // supersede — the same profile/server under an older key. It does NOT
    // remove an entry of ours that nothing being written replaces, which is
    // what the arithmetic here used to assume. On a Claude Desktop config wired
    // for `prod/appstore-connect` and `prod/unifi-protect`, writing the three
    // fixture servers supersedes neither, and the old formula read that correct
    // outcome as three entries vanishing.
    let writtenKeys = Set(written.keys)
    let writtenTargets = Set(written.values.compactMap { endpoint($0) })
    let added = writtenKeys.subtracting(originalServers.keys).count
    let superseded = originalServers.filter { key, value in
      !writtenKeys.contains(key) && ours.contains(key)
        && endpoint(value).map { writtenTargets.contains($0) } == true
    }.count
    check(
      "nothing vanished; \(superseded) entr\(superseded == 1 ? "y was" : "ies were") superseded",
      afterServers.count == originalServers.count + added - superseded)

    // The nested case, where value semantics bite.
    if let projects = before["projects"] as? [String: Any],
      let folder = projects.keys.sorted().first
    {
      // Through `reconciledProjects`, which is what the app writes project
      // blocks with. Every block keeps the entries of ours it already holds,
      // so the only change asked for is the new one in `folder`.
      var desired: [String: [String: [String: Any]]] = [:]
      for (key, block) in projects {
        let servers = (block as? [String: Any])?["mcpServers"] as? [String: Any] ?? [:]
        let ours = servers.compactMapValues { value -> [String: Any]? in
          ClientWiringMerge.isOurs(value) ? value as? [String: Any] : nil
        }
        if !ours.isEmpty { desired[key] = ours }
      }
      desired[folder, default: [:]].merge(entries { httpReach($0) }) { _, new in new }
      let nested = ClientWiringMerge.reconciledProjects(before, desired: desired)
      let afterProjects = nested["projects"] as? [String: Any] ?? [:]
      check(
        "all \(projects.count) project blocks survive a nested write",
        afterProjects.count == projects.count)
      var othersIntact = true
      for (key, value) in projects where key != folder {
        if !deepEqual(value, afterProjects[key]) { othersIntact = false }
      }
      check("the other \(projects.count - 1) project blocks are unchanged", othersIntact)
      let target = afterProjects[folder] as? [String: Any] ?? [:]
      check(
        "the write landed in the target folder",
        (target["mcpServers"] as? [String: Any])?["bastion-shopify"] != nil)
    }

    // The other direction: taking one of THEIR entries out of the real file has
    // to leave everything else exactly as it was.
    if let victim = ClientWiringMerge.foreignEntries(in: originalServers).first?.key {
      let pruned = ClientWiringMerge.removing(key: victim, from: before, rootKey: rootKey)
      let prunedServers = pruned[rootKey] as? [String: Any] ?? [:]
      check(
        "removing '\(victim)' drops exactly one entry",
        prunedServers.count == originalServers.count - 1 && prunedServers[victim] == nil)
      var siblingsIntact = true
      for (key, value) in originalServers where key != victim {
        if !deepEqual(value, prunedServers[key]) { siblingsIntact = false }
      }
      check("the other \(originalServers.count - 1) entries survive the removal", siblingsIntact)
      var topIntact = true
      for (key, value) in before where key != rootKey {
        if !deepEqual(value, pruned[key]) { topIntact = false }
      }
      check("every other top-level key survives the removal", topIntact)
    }

    // And the nested one, which is where most un-migrated servers actually live.
    let projectGroups = ClientWiringMerge.foreignProjectEntries(in: before)
    if let group = projectGroups.first, let victim = group.entries.first?.key {
      check("\(projectGroups.count) project folders hold a server Bastion did not write", true)
      let pruned = ClientWiringMerge.removing(
        key: victim, inProject: group.folder, from: before)
      let all = pruned["projects"] as? [String: Any] ?? [:]
      let originalProjects = before["projects"] as? [String: Any] ?? [:]
      var othersIntact = true
      for (key, value) in originalProjects where key != group.folder {
        if !deepEqual(value, all[key]) { othersIntact = false }
      }
      check(
        "the other \(originalProjects.count - 1) project blocks survive a nested removal",
        othersIntact)
      let target = all[group.folder] as? [String: Any] ?? [:]
      check(
        "the nested removal landed",
        (target["mcpServers"] as? [String: Any])?[victim] == nil)
      let originalTarget = originalProjects[group.folder] as? [String: Any] ?? [:]
      var targetKeysIntact = true
      for (key, value) in originalTarget where key != "mcpServers" {
        if !deepEqual(value, target[key]) { targetKeysIntact = false }
      }
      check("the target folder's other keys survive", targetKeysIntact)
    }

    if before["projects"] != nil {
      let folder = (before["projects"] as? [String: Any])?.keys.sorted().first ?? "/tmp/none"
      let reconciled = ClientWiringMerge.reconciledProjects(
        before, desired: [folder: ["bastion-probe": entry(httpReach("probe"))]])
      let beforeProjects = before["projects"] as? [String: Any] ?? [:]
      let afterProjects = reconciled["projects"] as? [String: Any] ?? [:]
      var otherBlocksIntact = true
      var fieldsIntact = true
      for (key, value) in beforeProjects {
        let hasOurs =
          ((value as? [String: Any])?["mcpServers"] as? [String: Any])?.values
          .contains(where: { ClientWiringMerge.isOurs($0) }) == true
        if key != folder && !hasOurs && !deepEqual(value, afterProjects[key]) {
          otherBlocksIntact = false
        }
      }
      for (field, value) in beforeProjects[folder] as? [String: Any] ?? [:]
      where field != "mcpServers" {
        if !deepEqual(value, (afterProjects[folder] as? [String: Any])?[field]) {
          fieldsIntact = false
        }
      }
      check(
        "reconciling one project block leaves the other \(beforeProjects.count - 1) alone",
        otherBlocksIntact)
      check("and every other field of the block it wrote", fieldsIntact)
    }
  }

  // MARK: - The whole point

  /// A config with other people's things in it comes back with all of them.
  static func unrelatedKeysSurvive() {
    print("\nUnrelated keys survive")
    let before: [String: Any] = [
      "mcpServers": [
        "github": ["type": "http", "url": "https://api.githubcopilot.com/mcp/"],
        "stripe": ["type": "http", "url": "https://mcp.stripe.com/"],
        "some-local": ["command": "npx", "args": ["-y", "some-server"]],
        // A loopback server that is NOT Bastion's: right host, wrong path shape.
        "other-local": ["type": "http", "url": "http://127.0.0.1:9000/mcp"],
      ],
      "coworkUserFilesPath": "/Users/x/Cowork",
      "preferences": ["theme": "dark"],
      "numberOfStartups": 41,
      "emptyString": "",
      "nullish": NSNull(),
    ]
    let out = ClientWiringMerge.merged(
      into: before, rootKey: "mcpServers",
      entries: entries { httpReach($0) })
    let servers = out["mcpServers"] as? [String: Any] ?? [:]

    check("top-level `coworkUserFilesPath` kept", out["coworkUserFilesPath"] as? String != nil)
    check("top-level `preferences` kept", (out["preferences"] as? [String: Any])?.count == 1)
    check("a number is still a number", out["numberOfStartups"] as? Int == 41)
    check("empty-string value kept", out["emptyString"] as? String == "")
    check("null value kept", out["nullish"] is NSNull)
    check("remote github kept", (servers["github"] as? [String: Any])?["url"] != nil)
    check("remote stripe kept", (servers["stripe"] as? [String: Any])?["url"] != nil)
    check(
      "third-party stdio server kept",
      (servers["some-local"] as? [String: Any])?["command"] as? String == "npx")
    check(
      "a different loopback server is not ours and survives",
      (servers["other-local"] as? [String: Any])?["url"] as? String == "http://127.0.0.1:9000/mcp")
    check("every server written", Self.servers.allSatisfy { servers["bastion-\($0.id)"] != nil })
    check("nothing else appeared", servers.count == 4 + Self.servers.count)
  }

  /// A rewire replaces what Bastion owns in its entry and nothing else.
  ///
  /// It used to replace the whole entry, and rewires happen unattended on every
  /// profile save: a server the user switched off in their client (`disabled`
  /// in Cursor, `enabled = false` in Codex) came straight back on, and a
  /// timeout they set was gone, while the pane went on reporting it disabled.
  static func rewireKeepsTheUsersOwnSettings() {
    print("\nA rewire keeps what the user added to our entries")
    let url = "http://127.0.0.1:8720/s/prod/shopify"
    let before: [String: Any] = [
      "mcpServers": [
        "bastion-prod-shopify": [
          "type": "http", "url": url, "headers": ["Authorization": "Bearer old"],
          "disabled": true, "timeout": 30,
        ]
      ]
    ]
    let out = ClientWiringMerge.merged(
      into: before, rootKey: "mcpServers",
      entries: [
        "bastion-prod-shopify": [
          "type": "http", "url": url, "headers": ["Authorization": "Bearer new"],
        ]
      ])
    let entry = (out["mcpServers"] as? [String: Any])?["bastion-prod-shopify"] as? [String: Any]
    check("the user's `disabled` survives", entry?["disabled"] as? Bool == true)
    check("and so does their timeout", entry?["timeout"] as? Int == 30)
    check(
      "while what Bastion owns is rewritten",
      (entry?["headers"] as? [String: Any])?["Authorization"] as? String == "Bearer new")

    // A key Bastion owns and no longer writes goes, rather than lingering
    // beside the shape that replaced it: http → bridge drops url and headers.
    let switched = ClientWiringMerge.merged(
      into: before, rootKey: "mcpServers",
      entries: [
        "bastion-prod-shopify": [
          "command": "/Applications/Bastion.app/Contents/Helpers/bastion-bridge",
          "args": ["--profile=prod", "--server=shopify"], "env": ["BASTION_TOKEN": "t"],
        ]
      ])
    let bridged =
      (switched["mcpServers"] as? [String: Any])?["bastion-prod-shopify"] as? [String: Any]
    check(
      "changing transport drops the old one's keys",
      bridged?["url"] == nil && bridged?["headers"] == nil && bridged?["type"] == nil)
    check("and still keeps the user's", bridged?["disabled"] as? Bool == true)
  }

  /// An empty file is what a config looks like halfway through another
  /// process rewriting it — truncate, then write. Read as `{}` there, the
  /// merge wrote back a file holding only Bastion's entries, and the backup
  /// was of the empty file.
  static func anEmptyReadIsReadAgain() {
    print("\nA config that is empty when first read")
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("bastion-empty-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    try? Data().write(to: url)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
      try? Data(#"{"theirs":1}"#.utf8).write(to: url)
    }
    let root = try? WiringFile.readJSON(url)
    check(
      "a file that fills in a moment later is read as what it became", root?["theirs"] as? Int == 1)

    try? Data().write(to: url)
    check(
      "a file that stays empty is still an empty config",
      (try? WiringFile.readJSON(url))?.isEmpty == true)

    // Codex's config.toml, where the same race is worse: the splice copies
    // every byte it does not own out of the document it read, so an empty read
    // writes back a file holding only Bastion's tables.
    let toml = FileManager.default.temporaryDirectory
      .appendingPathComponent("bastion-empty-\(UUID().uuidString).toml")
    defer { try? FileManager.default.removeItem(at: toml) }
    try? Data().write(to: toml)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
      try? Data("model = \"theirs\"\n".utf8).write(to: toml)
    }
    let document = try? WiringTOML.read(toml)
    check(
      "a config.toml that fills in a moment later is read as what it became",
      document?.text.contains("theirs") == true)

    try? Data().write(to: toml)
    check(
      "a config.toml that stays empty is still an empty document",
      (try? WiringTOML.read(toml))?.text.isEmpty == true)
  }

  /// A config that is a symlink into somebody's dotfiles repository.
  ///
  /// `replaceItemAt` refused to swap a symlink, so such a config could never be
  /// written; the backup `copyItem` made first was itself a symlink to the
  /// live file, not a snapshot of it; and the stamp was the link's own, so the
  /// changed-underneath check could not see the file change.
  static func aSymlinkedConfigIsWrittenThrough() {
    print("\nA config that is a symlink")
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("bastion-link-\(UUID().uuidString)")
    let dotfiles = root.appendingPathComponent("dotfiles", isDirectory: true)
    try? fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let real = dotfiles.appendingPathComponent("mcp.json")
    let link = root.appendingPathComponent("mcp.json")
    try? Data(#"{"old":true}"#.utf8).write(to: real)
    try? fm.createSymbolicLink(at: link, withDestinationURL: real)

    let stamp = WiringFile.stamp(of: link)
    var backup: URL?
    var threw: Error?
    do {
      backup = try WiringFile.write(
        Data(#"{"new":true}"#.utf8), to: link, backupSuffix: "bastion-backup", expecting: stamp)
    } catch {
      threw = error
    }
    check("it is written (\(threw.map { "\($0)" } ?? "no error"))", threw == nil)
    check(
      "through the link, into the file it points at",
      (try? Data(contentsOf: real)) == Data(#"{"new":true}"#.utf8))
    check(
      "and the link is still a link",
      (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil)
    let backedUp =
      backup.map { (try? fm.destinationOfSymbolicLink(atPath: $0.path)) == nil } ?? false
    check(
      "the backup is a copy of what was there, not a link to the live file",
      backedUp && backup.flatMap { try? Data(contentsOf: $0) } == Data(#"{"old":true}"#.utf8))

    // The stamp follows the link too, so a change to the real file is seen.
    let before = WiringFile.stamp(of: link)
    try? Data(#"{"changed by someone else":true,"padding":"xxxxxxxx"}"#.utf8).write(to: real)
    check(
      "a change to the file behind the link moves its stamp",
      WiringFile.stamp(of: link) != before)
  }

  /// Both entry shapes survive a write and read back as configured.
  static func bothTransportsRoundTrip() {
    print("\nBoth transports")
    for (name, reach) in [
      ("http", { (id: String) in httpReach(id) }),
      ("bridge", { (id: String) in bridgeReach(id) }),
    ] {
      let out = ClientWiringMerge.merged(
        into: [:], rootKey: "mcpServers", entries: entries(reach))
      let servers = out["mcpServers"] as? [String: Any] ?? [:]
      check(
        "\(name): audits as configured",
        ClientWiringMerge.audit(servers: servers, expected: expected(reach)) == .configured)
      check(
        "\(name): every entry is recognised as ours",
        servers.values.allSatisfy { ClientWiringMerge.isOurs($0) })
    }
    // The shapes are not interchangeable: a config wired for one and audited
    // against the other is stale, not configured. That is what a config written
    // before the bridge existed actually looks like.
    let httpOut = ClientWiringMerge.merged(
      into: [:], rootKey: "mcpServers", entries: entries { httpReach($0) })
    let servers = httpOut["mcpServers"] as? [String: Any] ?? [:]
    if case .stale = ClientWiringMerge.audit(
      servers: servers, expected: expected { bridgeReach($0) })
    {
      check("http config audited as a bridge config is stale", true)
    } else {
      check("http config audited as a bridge config is stale", false)
    }
  }

  /// `isOurs` must recognise what we wrote and nothing more.
  static func isOursIsNarrow() {
    print("\nisOurs is narrow")
    check(
      "our http endpoint",
      ClientWiringMerge.isOurs(["type": "http", "url": "http://127.0.0.1:8720/s/prod/shopify"]))
    check(
      "our http endpoint on another port",
      ClientWiringMerge.isOurs(["url": "http://127.0.0.1:9999/s/staging/keycloak"]))
    check(
      "localhost spelling",
      ClientWiringMerge.isOurs(["url": "http://localhost:8720/s/prod/shopify"]))
    check(
      "our bridge command",
      ClientWiringMerge.isOurs([
        "command": "/Applications/Bastion.app/Contents/Helpers/bastion-bridge"
      ]))
    check(
      "a bridge from a build directory, wherever it was",
      ClientWiringMerge.isOurs([
        "command": "/Users/x/D/Build/Products/Debug/Bastion.app/Contents/Helpers/bastion-bridge"
      ]))

    check(
      "a remote server is not ours", !ClientWiringMerge.isOurs(["url": "https://mcp.stripe.com/"]))
    check(
      "another loopback server is not ours",
      !ClientWiringMerge.isOurs(["url": "http://127.0.0.1:9000/mcp"]))
    check(
      "loopback with too many segments is not ours",
      !ClientWiringMerge.isOurs(["url": "http://127.0.0.1:8720/s/prod/shopify/extra"]))
    check(
      "loopback with too few segments is not ours",
      !ClientWiringMerge.isOurs(["url": "http://127.0.0.1:8720/s/prod"]))
    check(
      "a non-loopback host with our path shape is not ours",
      !ClientWiringMerge.isOurs(["url": "http://evil.example/s/prod/shopify"]))
    check("npx is not ours", !ClientWiringMerge.isOurs(["command": "npx", "args": ["-y", "x"]]))
    check("a string is not an entry", !ClientWiringMerge.isOurs("bastion-bridge"))
    check("a missing command is not ours", !ClientWiringMerge.isOurs(["args": []]))
    check("nil is not ours", !ClientWiringMerge.isOurs(nil))
  }

  /// A key is migrated only when we were the ones who wrote it.
  static func renamedKeysMigrateOnlyWhenOurs() {
    print("\nRenamed keys")
    // `shopify` here is the key the step-5 migration wrote — ours. `keycloak`
    // is somebody else's stdio server that happens to share the name.
    let before: [String: Any] = [
      "mcpServers": [
        "shopify": ["type": "http", "url": "http://127.0.0.1:8720/s/prod/shopify"],
        "keycloak": ["command": "npx", "args": ["-y", "someone-elses-keycloak"]],
      ]
    ]
    let out = ClientWiringMerge.merged(
      into: before, rootKey: "mcpServers", entries: entries { httpReach($0) })
    let after = out["mcpServers"] as? [String: Any] ?? [:]

    check("our own old key is removed", after["shopify"] == nil)
    check("replaced by the new key", after["bastion-shopify"] != nil)
    check("somebody else's same-named server survives", after["keycloak"] != nil)
    check(
      "and is untouched",
      (after["keycloak"] as? [String: Any])?["command"] as? String == "npx")
  }

  /// A profile that was deleted, which no rename can account for.
  static func retiredProfileEntryIsRemoved() {
    print("\nRetired profiles")
    // `staging-shopify` is a profile somebody has just deleted. Nothing being
    // written reaches `staging/shopify`, so without being told, the merge has
    // no way to tell it apart from an entry it simply is not touching today.
    let before: [String: Any] = [
      "mcpServers": [
        "prod-shopify": ["type": "http", "url": "http://127.0.0.1:8720/s/prod/shopify"],
        "staging-shopify": ["type": "http", "url": "http://127.0.0.1:8720/s/staging/shopify"],
        "prod-keycloak": ["type": "http", "url": "http://127.0.0.1:8720/s/prod/keycloak"],
        "theirs": ["command": "npx", "args": ["-y", "someone-elses-server"]],
      ]
    ]
    let entries = ["prod-shopify": entry(httpReach("shopify"))]

    let untold = ClientWiringMerge.merged(
      into: before, rootKey: "mcpServers", entries: entries)
    check(
      "without being told, a deleted profile's entry survives",
      (untold["mcpServers"] as? [String: Any])?["staging-shopify"] != nil)

    let out = ClientWiringMerge.merged(
      into: before, rootKey: "mcpServers", entries: entries,
      retiring: ["staging/shopify"])
    let after = out["mcpServers"] as? [String: Any] ?? [:]

    check("the retired profile's entry is gone", after["staging-shopify"] == nil)
    check("the profile that remains is still written", after["prod-shopify"] != nil)
    check(
      "an entry of ours for another server is left alone", after["prod-keycloak"] != nil)
    check("and so is somebody else's", after["theirs"] != nil)

    // The narrow bit: `retiring` names an endpoint, and reaching it is not
    // enough on its own — the entry still has to be one of ours.
    let foreign: [String: Any] = [
      "mcpServers": [
        "theirs": ["command": "npx", "args": ["--port", "8720", "--path", "/s/staging/shopify"]]
      ]
    ]
    let kept = ClientWiringMerge.merged(
      into: foreign, rootKey: "mcpServers", entries: [:], retiring: ["staging/shopify"])
    check(
      "retiring never reaches an entry isOurs does not claim",
      (kept["mcpServers"] as? [String: Any])?["theirs"] != nil)
  }

  /// A profile Bastion would refuse to serve leaves the file and comes back.
  static func withheldProfiles() {
    print("\nWithheld profiles")
    typealias E = ClientEligibility
    check("a usable profile is written", E.withheld(isEnabled: true, missing: []) == nil)
    check("a switched-off server is not", E.withheld(isEnabled: false, missing: []) == .serverOff)
    check(
      "nor a profile with nothing to sign in with",
      E.withheld(isEnabled: true, missing: ["TOKEN"]) == .needsCredentials(["TOKEN"]))
    check(
      "a keychain that cannot be read withholds nothing",
      E.withheld(isEnabled: true, missing: nil) == nil)
    check(
      "but a switched-off server is out whatever the keychain says",
      E.withheld(isEnabled: false, missing: nil) == .serverOff)

    check("a client left empty is remembered", E.remembers(entriesWritten: 0, withheld: 1) == true)
    check("one that has an entry is not", E.remembers(entriesWritten: 1, withheld: 1) == false)
    check(
      "and writing nothing forgets nothing", E.remembers(entriesWritten: 0, withheld: 0) == nil)

    let all = [
      "prod-shopify": entry(httpReach("shopify")), "prod-stripe": entry(httpReach("stripe")),
    ]
    var before = all as [String: Any]
    before["theirs"] = ["command": "npx"]
    let without = ClientWiringMerge.merged(
      into: ["mcpServers": before], rootKey: "mcpServers",
      entries: all.filter { $0.key != "prod-stripe" }, retiring: ["prod/stripe"])
    check(
      "only its own entry goes",
      Set((without["mcpServers"] as? [String: Any] ?? [:]).keys) == ["prod-shopify", "theirs"])
    let back = ClientWiringMerge.merged(into: without, rootKey: "mcpServers", entries: all)
    check(
      "and signing in puts the file back as it was",
      NSDictionary(dictionary: back).isEqual(to: ["mcpServers": before]))
  }

  /// The JSON half of `tomlWireIsIdempotent`.
  ///
  /// It did not matter while every write followed somebody pressing Configure.
  /// It matters now that a profile save and a launch rewire both write on their
  /// own: without this, each one rotates the backup of a file it had nothing to
  /// change in, and the previous version is lost to a copy of itself.
  static func jsonWriteIsIdempotent() {
    print("\nWriting the same JSON twice")
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(
      "bastion-wiring-\(UUID().uuidString)")
    try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }

    let config = directory.appendingPathComponent("config.json")
    try? #"{"mcpServers":{"github":{"url":"https://x"}}}"#
      .write(to: config, atomically: true, encoding: .utf8)

    guard let root = try? WiringFile.readJSON(config) else {
      return check("fixture reads back", false)
    }
    let merged = ClientWiringMerge.merged(
      into: root, rootKey: "mcpServers", entries: entries { httpReach($0) })

    let first = try? ClientWiringMerge.write(merged, to: config, backupSuffix: "bastion-backup")
    check("the first write lands", first != nil)
    let written = try? Data(contentsOf: config)

    // Re-read, re-merge, re-write: the path a second launch actually takes.
    let again = ClientWiringMerge.merged(
      into: (try? WiringFile.readJSON(config)) ?? [:], rootKey: "mcpServers",
      entries: entries { httpReach($0) })
    let second = try? ClientWiringMerge.write(again, to: config, backupSuffix: "bastion-backup")

    check("the second makes no backup", second == nil)
    check("and leaves the bytes alone", (try? Data(contentsOf: config)) == written)

    let left = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
    check("still exactly config + one backup", left.count == 2)

    // The file as its client last wrote it, which is never byte-for-byte what
    // JSONSerialization produces: Claude Code writes `"key": value` in
    // insertion order. Unchanged content must still be no write, or every
    // launch's rewire reformats ~/.claude.json and replaces its backup.
    let foreign = directory.appendingPathComponent("claude.json")
    let theirs = """
      {
        "numStartups": 3,
        "mcpServers": {
          "github": {
            "url": "https://x"
          }
        }
      }

      """
    try? theirs.write(to: foreign, atomically: true, encoding: .utf8)
    let unchanged = (try? WiringFile.readJSON(foreign)) ?? [:]
    let noop = try? ClientWiringMerge.write(unchanged, to: foreign, backupSuffix: "bastion-backup")
    check("a client-formatted file with nothing to change makes no backup", noop == nil)
    check(
      "and keeps the client's formatting",
      (try? String(contentsOf: foreign, encoding: .utf8)) == theirs)
  }

  /// What an entry reaches, which is what makes a rename recognisable.
  static func targetReadsBothShapes() {
    print("\nEndpoints")
    func endpoint(_ entry: Any?) -> String? {
      ClientWiringMerge.target(of: entry).map { "\($0.profile)/\($0.server)" }
    }
    check("http", endpoint(entry(httpReach("shopify"))) == "prod/shopify")
    check(
      "http on another port", endpoint(entry(httpReach("shopify", port: 9999))) == "prod/shopify")
    check(
      "bridge", endpoint(entry(bridgeReach("keycloak", profile: "staging"))) == "staging/keycloak")
    check(
      "bridge from another bundle",
      endpoint(
        entry(bridgeReach("stripe", command: "/Users/x/B.app" + ClientWiringMerge.bridgeSuffix)))
        == "prod/stripe")
    check(
      "a foreign stdio entry reaches nothing",
      endpoint(["command": "npx", "args": ["-y", "x"]]) == nil)
    check(
      "a foreign loopback URL reaches nothing",
      endpoint(["url": "http://127.0.0.1:9000/mcp"]) == nil)
    check("a bridge with no args reaches nothing", endpoint(["command": bridge]) == nil)
    check(
      "a bridge with an empty flag reaches nothing",
      endpoint(["command": bridge, "args": ["--profile=", "--server=x"]]) == nil)
    check("nil reaches nothing", endpoint(nil) == nil)
  }

  /// Changing the prefix renames our entries rather than duplicating them.
  ///
  /// The bug this exists to prevent is two MCP servers in a client's list
  /// pointing at one endpoint, which is what the old fixed `legacy` list would
  /// have produced the first time somebody turned the prefix off.
  static func prefixChangeLeavesOneEntry() {
    print("\nChanging the prefix")
    let wired = ClientWiringMerge.merged(
      into: [:], rootKey: "mcpServers", entries: entries { httpReach($0) })
    let renamed = ClientWiringMerge.merged(
      into: wired, rootKey: "mcpServers", entries: entries(prefix: "") { httpReach($0) })
    let after = renamed["mcpServers"] as? [String: Any] ?? [:]
    check("the new key is there", after["shopify"] != nil)
    check("the old key is gone", after["bastion-shopify"] == nil)
    check("one entry per server, not two", after.count == servers.count)

    let again = ClientWiringMerge.merged(
      into: renamed, rootKey: "mcpServers", entries: entries(prefix: "mcp-") { httpReach($0) })
    let afterAgain = again["mcpServers"] as? [String: Any] ?? [:]
    check("renaming a second time still leaves one each", afterAgain.count == servers.count)
    check("under the newest name", afterAgain["mcp-shopify"] != nil)

    // A rename is decided by the endpoint, so an entry of ours for a profile
    // this write does not mention is left exactly where it is. That is what
    // stops wiring a subset from deleting the rest.
    let others: [String: Any] = [
      "mcpServers": ["staging-shopify": entry(httpReach("shopify", profile: "staging"))]
    ]
    let kept = ClientWiringMerge.merged(
      into: others, rootKey: "mcpServers", entries: entries(prefix: "") { httpReach($0) })
    check(
      "another profile's entry is not swept up",
      (kept["mcpServers"] as? [String: Any])?["staging-shopify"] != nil)

    // The transport can change under a rename too — Claude Desktop's bridge
    // entry and an HTTP entry for the same profile are the same entry.
    let crossed: [String: Any] = ["mcpServers": ["bastion-shopify": entry(bridgeReach("shopify"))]]
    let swapped = ClientWiringMerge.merged(
      into: crossed, rootKey: "mcpServers", entries: entries(prefix: "") { httpReach($0) })
    let swappedServers = swapped["mcpServers"] as? [String: Any] ?? [:]
    check("a rename across transports leaves one entry", swappedServers["bastion-shopify"] == nil)
    check("and it is the new shape", swappedServers.count == servers.count)
  }

  /// A key taken by somebody else's server is named, never quietly replaced.
  static func collisionsAreNamedNotOverwritten() {
    print("\nCollisions")
    let existing: [String: Any] = [
      "shopify": ["command": "npx", "args": ["-y", "@shopify/mcp"]],
      "keycloak": entry(httpReach("keycloak")),
    ]
    let taken = ClientWiringMerge.collisions(
      servers: existing, keys: ["shopify", "keycloak", "stripe"])
    check("names the key somebody else holds", taken == ["shopify"])
    check(
      "one of ours is not a collision, whatever port it names",
      ClientWiringMerge.collisions(
        servers: ["shopify": entry(httpReach("shopify", port: 9999))], keys: ["shopify"]
      ).isEmpty)
    check(
      "one of ours from a bundle that has moved is not a collision",
      ClientWiringMerge.collisions(
        servers: [
          "shopify": entry(
            bridgeReach("shopify", command: "/Users/x/B.app" + ClientWiringMerge.bridgeSuffix))
        ], keys: ["shopify"]
      ).isEmpty)
    check(
      "an empty config collides with nothing",
      ClientWiringMerge.collisions(servers: [:], keys: ["shopify"]).isEmpty)

    // And the audit says collision rather than stale. Stale invites the one
    // action that would destroy the entry: write over it.
    let audit = ClientWiringMerge.audit(
      servers: ["bastion-shopify": ["command": "npx", "args": ["-y", "@shopify/mcp"]]],
      expected: expected { httpReach($0) })
    check(
      "a foreign entry under our key audits as a collision", audit == .collides(["bastion-shopify"])
    )
    check(
      "and outranks the servers that are merely missing",
      { if case .collides = audit { return true } else { return false } }())
  }

  static func staleIsDecidedByWhereItPoints() {
    print("\nStale")
    let servers: [String: Any] = Dictionary(
      uniqueKeysWithValues: Self.servers.map {
        ("bastion-\($0.id)", entry(httpReach($0.id, port: 9999)) as Any)
      })
    if case .stale(let found) = ClientWiringMerge.audit(
      servers: servers, expected: expected { httpReach($0) })
    {
      check("a different port is stale", found.contains("9999"))
    } else {
      check("a different port is stale", false)
    }

    let old = "/Users/x/Downloads/Bastion.app" + ClientWiringMerge.bridgeSuffix
    let bridged: [String: Any] = Dictionary(
      uniqueKeysWithValues: Self.servers.map {
        ("bastion-\($0.id)", entry(bridgeReach($0.id, command: old)) as Any)
      })
    if case .stale(let found) = ClientWiringMerge.audit(
      servers: bridged, expected: expected { bridgeReach($0) })
    {
      check("reports the path it actually found", found.hasPrefix("/Users/x/Downloads"))
    } else {
      check("reports the path it actually found", false)
    }
  }

  static func incompleteVersusNotConfigured() {
    print("\nIncomplete versus not configured")
    check(
      "an empty config is notConfigured",
      ClientWiringMerge.audit(servers: [:], expected: expected { httpReach($0) }) == .notConfigured)

    var partial = entries { httpReach($0) }
    partial.removeValue(forKey: "bastion-keycloak")
    partial.removeValue(forKey: "bastion-stripe")
    let audit = ClientWiringMerge.audit(
      servers: partial as [String: Any], expected: expected { httpReach($0) })
    check("one of three present is incomplete", audit == .incomplete(["Keycloak", "Stripe"]))
    check(
      "and names them in the order given",
      {
        if case .incomplete(let names) = audit { return names == ["Keycloak", "Stripe"] }
        return false
      }())
  }

  static func unwiringRemovesOnlyOurs() {
    print("\nUnwiring")
    let before: [String: Any] = [
      "mcpServers": [
        "bastion-shopify": entry(httpReach("shopify")),
        "github": ["type": "http", "url": "https://api.githubcopilot.com/mcp/"],
        "some-local": ["command": "npx", "args": ["-y", "x"]],
      ],
      "preferences": ["theme": "dark"],
    ]
    let out = ClientWiringMerge.unmerged(from: before, rootKey: "mcpServers")
    let after = out["mcpServers"] as? [String: Any] ?? [:]
    check("ours is gone", after["bastion-shopify"] == nil)
    check("github survives", after["github"] != nil)
    check("the local server survives", after["some-local"] != nil)
    check("unrelated top-level keys survive", out["preferences"] != nil)
    check("nothing else was removed", after.count == 2)
  }

  static func nonObjectJSONRefused() {
    print("\nMalformed input")
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("bastion-wiring-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    for (label, contents) in [
      ("an array", "[1,2,3]"), ("a string", "\"hello\""), ("garbage", "{{{"),
    ] {
      let url = directory.appendingPathComponent("\(UUID().uuidString).json")
      try? contents.write(to: url, atomically: true, encoding: .utf8)
      var threw = false
      do { _ = try WiringFile.readJSON(url) } catch { threw = true }
      check("\(label) throws rather than being overwritten", threw)
    }

    let empty = directory.appendingPathComponent("empty.json")
    try? "".write(to: empty, atomically: true, encoding: .utf8)
    check("an empty file reads as {}", (try? WiringFile.readJSON(empty))?.isEmpty == true)
  }

  static func backupAndNoLitter() {
    print("\nWriting")
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(
      "bastion-wiring-\(UUID().uuidString)")
    try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }

    let config = directory.appendingPathComponent("config.json")
    let original = #"{"mcpServers":{"github":{"url":"https://x"}},"preferences":{"theme":"dark"}}"#
    try? original.write(to: config, atomically: true, encoding: .utf8)

    guard let root = try? WiringFile.readJSON(config) else {
      return check("fixture reads back", false)
    }
    let merged = ClientWiringMerge.merged(
      into: root, rootKey: "mcpServers", entries: entries { httpReach($0) })
    let backup = try? ClientWiringMerge.write(merged, to: config, backupSuffix: "bastion-backup")

    check("a backup was made", backup != nil)
    check(
      "the backup holds the original bytes",
      (try? String(contentsOf: backup!, encoding: .utf8)) == original)
    check(
      "the config was replaced", (try? WiringFile.readJSON(config))?["mcpServers"] != nil)
    check(
      "the unrelated key survived the round trip",
      ((try? WiringFile.readJSON(config))?["preferences"] as? [String: Any]) != nil)

    let mode = (try? fm.attributesOfItem(atPath: config.path))?[.posixPermissions] as? NSNumber
    check("the written config is 0600 — it now carries a token", mode?.intValue == 0o600)

    let left = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
    check("no .tmp left behind", !left.contains { $0.hasSuffix(".tmp") })
    check("exactly config + backup", left.count == 2)

    let fresh = directory.appendingPathComponent("nested/deeper/new.json")
    let none = try? ClientWiringMerge.write(["a": 1], to: fresh, backupSuffix: "bastion-backup")
    check("no backup for a file that did not exist", none == nil)
    check("parent directories created", fm.fileExists(atPath: fresh.path))
  }

  /// The ninety-eight-project case: writing into one folder must not disturb
  /// the others, and must not be defeated by dictionary value semantics.
  static func projectScopeIsIsolated() {
    print("\nProject scope")
    let root: [String: Any] = [
      "mcpServers": ["global-one": ["command": "npx"]],
      "projects": [
        "/Users/x/a": ["mcpServers": ["theirs": ["command": "npx"]], "history": [1, 2, 3]],
        "/Users/x/b": ["mcpServers": [:]],
        "/Users/x/c": ["allowedTools": ["Bash"]],
      ],
    ]

    check(
      "a folder with servers is read",
      ClientWiringMerge.projectScopeServers(in: root, folder: "/Users/x/a")?.count == 1)
    check(
      "a known folder with no servers reads as empty, not absent",
      ClientWiringMerge.projectScopeServers(in: root, folder: "/Users/x/b")?.isEmpty == true)
    check(
      "a folder Claude Code knows but has no mcpServers for reads as empty",
      ClientWiringMerge.projectScopeServers(in: root, folder: "/Users/x/c")?.isEmpty == true)
    check(
      "an unknown folder is nil, not empty",
      ClientWiringMerge.projectScopeServers(in: root, folder: "/Users/x/zzz") == nil)

    let out = ClientWiringMerge.reconciledProjects(
      root, desired: ["/Users/x/a": entries { httpReach($0) }])
    let projects = out["projects"] as? [String: Any] ?? [:]
    let a = projects["/Users/x/a"] as? [String: Any] ?? [:]
    let aServers = a["mcpServers"] as? [String: Any] ?? [:]

    check("the write actually landed", aServers["bastion-shopify"] != nil)
    check("their server in that folder survives", aServers["theirs"] != nil)
    check("other keys in that folder survive", (a["history"] as? [Int])?.count == 3)
    check(
      "the other folders are untouched",
      (projects["/Users/x/b"] as? [String: Any])?["mcpServers"] as? [String: Any] != nil
        && (projects["/Users/x/c"] as? [String: Any])?["allowedTools"] != nil)
    check(
      "user scope is untouched",
      (out["mcpServers"] as? [String: Any])?["global-one"] != nil)
    check(
      "writing to a folder that did not exist creates only that folder",
      {
        let fresh = ClientWiringMerge.reconciledProjects(
          root, desired: ["/Users/x/new": entries { httpReach($0) }])
        let all = fresh["projects"] as? [String: Any] ?? [:]
        return all.count == 4 && (all["/Users/x/new"] as? [String: Any]) != nil
      }())
  }

  // MARK: - Per-entry status

  /// `audit` is `state` reduced. The pane draws a badge per entry from `state`
  /// and a sentence in its header from `audit`, so the thing worth proving is
  /// not either one alone but that they cannot disagree.
  static func perEntryStateAgreesWithAudit() {
    print("\nPer-entry state")

    let reach = httpReach("shopify")
    let mine = entry(reach)

    check(
      "an absent key is missing",
      ClientWiringMerge.state(of: [:], key: "bastion-shopify", reach: reach) == .missing)
    check(
      "a key holding something that is not an object is missing",
      ClientWiringMerge.state(
        of: ["bastion-shopify": "nonsense"], key: "bastion-shopify", reach: reach) == .missing)
    check(
      "our entry pointing where it should matches",
      ClientWiringMerge.state(
        of: ["bastion-shopify": mine], key: "bastion-shopify", reach: reach) == .matches)
    check(
      "our entry on a previous port is stale, and says where it points",
      ClientWiringMerge.state(
        of: ["bastion-shopify": entry(httpReach("shopify", port: 8719))],
        key: "bastion-shopify", reach: reach)
        == .stale("http://127.0.0.1:8719/s/prod/shopify"))
    check(
      "the other transport is stale too, not a match",
      ClientWiringMerge.state(
        of: ["bastion-shopify": entry(bridgeReach("shopify"))],
        key: "bastion-shopify", reach: reach) == .stale(bridge))
    check(
      "a bridge entry from a bundle that has moved is stale, not foreign",
      ClientWiringMerge.state(
        of: [
          "bastion-shopify": entry(
            bridgeReach("shopify", command: "/old" + ClientWiringMerge.bridgeSuffix))
        ],
        key: "bastion-shopify", reach: bridgeReach("shopify"))
        == .stale("/old" + ClientWiringMerge.bridgeSuffix))
    check(
      "somebody else's server is foreign, and names what is there",
      ClientWiringMerge.state(
        of: ["bastion-shopify": ["command": "npx", "args": ["-y", "@shopify/mcp"]]],
        key: "bastion-shopify", reach: reach) == .foreign("npx"))
    check(
      "an entry with neither command nor url is foreign with nothing to name",
      ClientWiringMerge.state(
        of: ["bastion-shopify": ["type": "http"]], key: "bastion-shopify", reach: reach)
        == .foreign(nil))

    // The reduction, over every shape the aggregate distinguishes.
    let expect = expected { httpReach($0) }
    func folded(_ servers: [String: Any]) -> ClientWiringMerge.Audit {
      ClientWiringMerge.audit(
        states: expect.map {
          (
            key: $0.key, label: $0.label,
            state: ClientWiringMerge.state(of: servers, key: $0.key, reach: $0.reach)
          )
        })
    }
    let cases: [(String, [String: Any])] = [
      ("empty", [:]),
      ("fully wired", entries { httpReach($0) }),
      ("half wired", ["bastion-shopify": mine]),
      ("one stale", entries { $0 == "stripe" ? httpReach($0, port: 8719) : httpReach($0) }),
      (
        "one taken",
        {
          var s = entries { httpReach($0) }
          s["bastion-stripe"] = ["command": "npx"]
          return s
        }()
      ),
    ]
    for (label, servers) in cases {
      check(
        "audit agrees with the folded states: \(label)",
        ClientWiringMerge.audit(servers: servers, expected: expect) == folded(servers))
    }
  }

  // MARK: - What Bastion did not write

  /// The list the client pane shows under "other servers in this file". Getting
  /// this wrong in the generous direction offers a Remove button for an entry
  /// Bastion itself wrote; in the stingy direction it hides a server that is
  /// still going around the gateway.
  static func foreignEntriesAreEverythingNotOurs() {
    print("\nForeign entries")

    let servers: [String: Any] = [
      "bastion-shopify": entry(httpReach("shopify")),
      "bastion-keycloak": entry(bridgeReach("keycloak")),
      "moved": entry(bridgeReach("stripe", command: "/old" + ClientWiringMerge.bridgeSuffix)),
      "theirs": ["command": "npx", "args": ["-y", "@playwright/mcp"]],
      "remote": ["type": "http", "url": "https://mcp.stripe.com"],
      "their-local": ["type": "http", "url": "http://127.0.0.1:9000/mcp"],
      "junk": ["type": "http"],
    ]
    let found = ClientWiringMerge.foreignEntries(in: servers)

    check("sorted by key", found.map(\.key) == found.map(\.key).sorted())
    check(
      "only what is not ours, including a bridge from a bundle that has moved",
      found.map(\.key) == ["junk", "remote", "their-local", "theirs"])
    check(
      "a command entry names its command",
      found.first { $0.key == "theirs" }?.identity == "npx")
    check(
      "a url entry names its url",
      found.first { $0.key == "remote" }?.identity == "https://mcp.stripe.com")
    check(
      "a loopback url that is not ours is still listed",
      found.first { $0.key == "their-local" }?.identity == "http://127.0.0.1:9000/mcp")
    check(
      "an entry with neither has no identity to name",
      found.first { $0.key == "junk" }?.identity == nil)
    check("nothing at all is an empty list", ClientWiringMerge.foreignEntries(in: [:]).isEmpty)

    let root: [String: Any] = [
      "mcpServers": ["theirs": ["command": "npx"]],
      "projects": [
        "/Users/x/a": ["mcpServers": ["theirs": ["command": "npx"]]],
        "/Users/x/b": ["mcpServers": ["bastion-shopify": entry(httpReach("shopify"))]],
        "/Users/x/c": ["mcpServers": [:]],
        "/Users/x/d": ["allowedTools": ["Bash"]],
      ],
    ]
    let groups = ClientWiringMerge.foreignProjectEntries(in: root)
    check(
      "only folders holding something not ours are listed",
      groups.map(\.folder) == ["/Users/x/a"])
    check("and the entries in them are named", groups.first?.entries.map(\.key) == ["theirs"])
    check(
      "a file with no projects key has no project entries",
      ClientWiringMerge.foreignProjectEntries(in: ["mcpServers": [:]]).isEmpty)
  }

  // MARK: - Taking one entry out

  /// The destructive half, and the one place the app deletes something it did
  /// not write. Every check here is a way it could take out more than it was
  /// asked to.
  static func removingTakesExactlyOneKey() {
    print("\nRemoving one entry")

    let root: [String: Any] = [
      "numStartups": 42,
      "mcpServers": [
        "bastion-shopify": entry(httpReach("shopify")),
        "theirs": ["command": "npx", "args": ["-y", "@playwright/mcp"]],
        "other": ["command": "uvx", "env": ["A": "b"]],
      ],
      "projects": [
        "/Users/x/a": [
          "mcpServers": ["theirs": ["command": "npx"], "kept": ["command": "uvx"]],
          "history": [1, 2, 3],
        ],
        "/Users/x/b": ["mcpServers": ["theirs": ["command": "npx"]]],
      ],
    ]

    let out = ClientWiringMerge.removing(key: "theirs", from: root, rootKey: "mcpServers")
    let servers = out["mcpServers"] as? [String: Any] ?? [:]
    check("the named entry is gone", servers["theirs"] == nil)
    check("exactly one entry went", servers.count == 2)
    check(
      "the siblings are byte-identical",
      deepEqual(servers["other"], (root["mcpServers"] as? [String: Any])?["other"])
        && deepEqual(servers["bastion-shopify"], entry(httpReach("shopify"))))
    check("unrelated top-level keys survive", (out["numStartups"] as? Int) == 42)
    check("the projects block is untouched", deepEqual(out["projects"], root["projects"]))

    check(
      "removing one of OURS is refused — that is what unwire is for",
      deepEqual(
        ClientWiringMerge.removing(key: "bastion-shopify", from: root, rootKey: "mcpServers"),
        root))
    check(
      "removing a key that is not there changes nothing",
      deepEqual(ClientWiringMerge.removing(key: "nope", from: root, rootKey: "mcpServers"), root))
    check(
      "removing under a root key the file does not have changes nothing",
      deepEqual(ClientWiringMerge.removing(key: "theirs", from: root, rootKey: "servers"), root))
    check(
      "emptying the object leaves it empty rather than absent",
      {
        let one: [String: Any] = ["mcpServers": ["theirs": ["command": "npx"]]]
        let empty = ClientWiringMerge.removing(key: "theirs", from: one, rootKey: "mcpServers")
        return (empty["mcpServers"] as? [String: Any])?.isEmpty == true
      }())

    // The nested case, where dictionary value semantics defeat the obvious code.
    let nested = ClientWiringMerge.removing(key: "theirs", inProject: "/Users/x/a", from: root)
    let projects = nested["projects"] as? [String: Any] ?? [:]
    let a = projects["/Users/x/a"] as? [String: Any] ?? [:]
    let aServers = a["mcpServers"] as? [String: Any] ?? [:]
    check("the nested removal actually landed", aServers["theirs"] == nil)
    check("the other server in that folder survives", aServers["kept"] != nil)
    check("the folder's other keys survive", (a["history"] as? [Int])?.count == 3)
    check(
      "the other folder is untouched",
      deepEqual(projects["/Users/x/b"], (root["projects"] as? [String: Any])?["/Users/x/b"]))
    check(
      "user scope is untouched by a nested removal",
      deepEqual(nested["mcpServers"], root["mcpServers"]))
    check(
      "a folder the file does not know changes nothing",
      deepEqual(
        ClientWiringMerge.removing(key: "theirs", inProject: "/Users/x/zz", from: root), root))
  }

  // MARK: - The TOML client

  /// Shaped like the real `~/.codex/config.toml`: hand-written structure around
  /// the servers, a quoted-key table, and a multi-line string full of prose
  /// sitting exactly where it can do the most damage.
  static let codexConfig = """
    model = "gpt-5.6-sol"

    [features]
    multi_agent = true

    [projects."/Users/olivier/Projects/swift-r2"]
    trust_level = "trusted"

    [desktop]
    git-commit-instructions = \"\"\"
    ## Notes

    - Never write [mcp_servers.ghost] in a commit message
    - A # here is prose, not a comment
    \"\"\"

    # the servers Codex starts itself
    [mcp_servers.node_repl]
    args = []
    command = "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl"
    startup_timeout_sec = 120

    [mcp_servers.node_repl.env]
    CODEX_HOME = "/Users/olivier/.codex"

    [mcp_servers.computer-use]
    command = "./Codex Computer Use.app/Contents/MacOS/SkyComputerUseClient"
    args = ["mcp"]
    enabled = false

    [shell_environment_policy.set]
    SHA = "9230e2bd"

    """

  static func scanned(_ text: String) -> WiringTOML.Document? {
    try? WiringTOML.scan(text)
  }

  /// A server's spans as 1-based inclusive line pairs, for readable checks.
  static func spans(_ document: WiringTOML.Document, _ name: String) -> [[Int]] {
    (document.tables[name]?.ranges ?? []).map { [$0.lowerBound + 1, $0.upperBound] }
  }

  static func line(_ document: WiringTOML.Document, _ index: Int) -> String {
    index < document.lines.count ? String(document.text[document.lines[index]]) : ""
  }

  static func names(_ document: WiringTOML.Document?) -> [String] {
    (document?.tables.keys.map { $0 } ?? []).sorted()
  }

  static func tomlScannerFindsEveryServer() {
    print("\nFinding the servers in a TOML config")
    guard let doc = scanned(codexConfig) else { return check("the fixture scans", false) }

    check("both servers are found", names(doc) == ["computer-use", "node_repl"])
    check(
      "a quoted project table is not a server",
      doc.tables["/Users/olivier/Projects/swift-r2"] == nil)

    // Header through last-line-that-says-something, twice: the table and its
    // subtable, with the blank line between them belonging to neither.
    check(
      "the spans are exactly the lines that hold it",
      spans(doc, "node_repl") == [[18, 21], [23, 24]])
    check(
      "a subtable extends its server rather than starting a new one",
      spans(doc, "node_repl").count == 2)
    check(
      "and the second span is that subtable",
      line(doc, doc.tables["node_repl"]?.ranges.last?.lowerBound ?? 0)
        .hasPrefix("[mcp_servers.node_repl.env]"))

    // A span ends at the last line that says something. The blank line under it
    // belongs to the table below, which is what stops an unwire eating somebody
    // else's separator.
    check(
      "a span stops before the blank line under it",
      line(doc, doc.tables["computer-use"]?.ranges.first?.upperBound ?? 0)
        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

    check("values are read", doc.tables["node_repl"]?.value["args"] as? [Any] != nil)
    check(
      "including the command a foreign entry is recognised by",
      (doc.tables["node_repl"]?.value["command"] as? String)?.hasSuffix("node_repl") == true)
    check(
      "a subtable's values land under it",
      ((doc.tables["node_repl"]?.value["env"] as? [String: Any])?["CODEX_HOME"] as? String)
        == "/Users/olivier/.codex")
    check("a hyphenated bare name is a name", doc.tables["computer-use"] != nil)
    check("enabled = false is read", doc.tables["computer-use"]?.isDisabled == true)
    check("and a server without it is not disabled", doc.tables["node_repl"]?.isDisabled == false)
    check("the disabled set names it", doc.disabled == ["computer-use"])

    // Where new blocks land: past the last server, before the blank line that
    // separates it from the next table.
    check(
      "the anchor is just past the last server span",
      doc.anchor == (doc.tables["computer-use"]?.ranges.first?.upperBound ?? -1))

    let quoted = scanned("[mcp_servers.\"my server\"]\nurl = \"http://x/\"\n")
    check("a quoted table name is unquoted", quoted?.tables["my server"] != nil)

    let parent = scanned(
      "[mcp_servers]\nfoo = { command = \"/bin/foo\" }\nbar = { url = \"http://y/\" }\n")
    check("a bare [mcp_servers] table names its keys as servers", names(parent) == ["bar", "foo"])
    check("and parses them", (parent?.tables["foo"]?.value["command"] as? String) == "/bin/foo")
    check("each inline entry owns exactly its own line", parent?.tables["bar"]?.ranges == [2..<3])

    check("a file with no servers has none", scanned("model = \"x\"\n")?.tables.isEmpty == true)
    check("and anchors at the end of it", scanned("model = \"x\"\n")?.anchor == 1)
    check("an empty file scans", scanned("")?.tables.isEmpty == true)
  }

  /// The failure a line-oriented scanner walks into, stated as a check.
  ///
  /// The real config keeps a multi-line string of markdown directly above its
  /// first server. Prose is allowed to contain a bracket at column 0, a hash,
  /// and the words of a table header; none of it is TOML.
  static func tomlScannerIsNotFooledByProse() {
    print("\nProse in a TOML config is not TOML")
    guard let doc = scanned(codexConfig) else { return check("the fixture scans", false) }

    check("a table header inside a string mints no server", doc.tables["ghost"] == nil)
    check("exactly two servers, not three", doc.tables.count == 2)
    check(
      "and the real header after the string is found at its own line",
      line(doc, doc.tables["node_repl"]?.ranges.first?.lowerBound ?? 0)
        .hasPrefix("[mcp_servers.node_repl]"))

    let literal = scanned(
      "a = '''\n[mcp_servers.ghost]\n# not a comment\n'''\n"
        + "[mcp_servers.real]\nurl = \"http://z/\"\n")
    check("a literal multi-line string is opaque too", names(literal) == ["real"])

    check(
      "a hash inside a literal string does not start a comment",
      (scanned("[mcp_servers.a]\ncommand = '/bin/x#y'\n")?.tables["a"]?.value["command"]
        as? String) == "/bin/x#y")
    check(
      "an escaped quote does not end a basic string",
      (scanned("[mcp_servers.a]\ncommand = \"/bin/\\\"x\"\n")?.tables["a"]?.value["command"]
        as? String) == "/bin/\"x")
    check(
      "a comment naming a table is still a comment",
      scanned("# [mcp_servers.ghost]\nmodel = \"x\"\n")?.tables.isEmpty == true)
    check(
      "a dot inside a quoted key is not a path separator",
      scanned("[mcp_servers.\"a.b\"]\nurl = \"http://q/\"\n")?.tables["a.b"] != nil)
  }

  /// Values are best effort, and best effort means omitting rather than
  /// guessing. Nothing omitted here could have been a `command` or a `url`, so
  /// nothing downstream is poorer for it.
  static func tomlValuesDegradeRatherThanLie() {
    print("\nA value this cannot type is omitted, not guessed")
    let text = """
      [mcp_servers.a]
      command = "/bin/a"
      when = 1979-05-27T07:32:00Z
      ratio = 0.5
      big = 1_000
      nested = [[1, 2], [3]]
      spread = [
        "one",
      ]
      after = "still read"

      """
    guard let doc = scanned(text), let table = doc.tables["a"] else {
      return check("it scans", false)
    }
    check("the command is right", (table.value["command"] as? String) == "/bin/a")
    check("a datetime is omitted", table.value["when"] == nil)
    check("a float is omitted", table.value["ratio"] == nil)
    check("an underscored integer is omitted", table.value["big"] == nil)
    check("a nested array is read", (table.value["nested"] as? [Any])?.count == 2)
    check("a multi-line array is omitted", table.value["spread"] == nil)
    check("and the key after it is still read", (table.value["after"] as? String) == "still read")
    check("the span covers all of it, continuation lines included", spans(doc, "a") == [[1, 10]])
    check(
      "a plain integer is read",
      (scanned("[mcp_servers.a]\nn = 12\n")?.tables["a"]?.value["n"] as? Int) == 12)
  }

  /// The invariant, from both ends.
  ///
  /// A server this can see but not describe must still be NAMED, because the
  /// name is what `collisions` refuses on. Dropping it would let a wire append a
  /// second `[mcp_servers.<name>]`, and a duplicate key does not cost one entry
  /// — it costs the whole file.
  static func tomlNamesWhatItCannotParse() {
    print("\nA server this cannot describe is still a server")
    let text = """
      [mcp_servers.stripe]
      when = 1979-05-27T07:32:00Z
      ratio = 0.5

      [mcp_servers.opaque]

      [mcp_servers.inline]
      command = { not = "a string" }

      """
    guard let doc = scanned(text) else { return check("it scans", false) }
    check("all three are named", names(doc) == ["inline", "opaque", "stripe"])
    check("even with nothing typed under it", doc.tables["stripe"]?.value.isEmpty == true)
    check("even with nothing under it at all", doc.tables["opaque"]?.value.isEmpty == true)

    // The consequence, which is the whole reason for the invariant.
    let servers = doc.servers
    check(
      "so none of them reads as ours",
      servers.allSatisfy { !ClientWiringMerge.isOurs($0.value) })
    check(
      "and a key we would write is refused rather than duplicated",
      ClientWiringMerge.collisions(servers: servers, keys: ["stripe", "keycloak"]) == ["stripe"])
    check(
      "an entry whose command is not a string names no identity",
      ClientWiringMerge.identity(of: doc.tables["inline"]?.value) == nil)
    check(
      "and is listed as foreign anyway",
      ClientWiringMerge.foreignEntries(in: servers).map { $0.key }
        == ["inline", "opaque", "stripe"])
  }

  /// The TOML half of `rewireKeepsTheUsersOwnSettings`. Codex re-renders our
  /// block rather than merging into it, so what is carried has to be readable
  /// — and a value the scanner could not type is refused, never dropped.
  static func tomlRewireKeepsTheUsersOwnSettings() {
    print("\nA TOML rewire keeps what the user added to our block")
    let url = "http://127.0.0.1:\(port)/s/prod/shopify"
    let text = """
      model = "o3"

      [mcp_servers.shopify]
      url = "\(url)"
      http_headers = { Authorization = "Bearer old" }
      enabled = false
      startup_timeout_sec = 20
      enabled_tools = ["get_shop"]
      """
    guard let doc = scanned(text) else {
      check("the fixture scans", false)
      return
    }
    let fresh = ["shopify": tomlEntry("shopify", token: "new")]
    let carried = try? ClientWiringMerge.carried(doc, upserting: fresh)
    let rewritten = carried.map { WiringTOML.spliced(doc, removing: [], upserting: $0) }
    let block = rewritten.flatMap(scanned)?.tables["shopify"]?.value
    check("the user's `enabled = false` survives", block?["enabled"] as? Bool == false)
    check("and their timeout", block?["startup_timeout_sec"] as? Int == 20)
    check("and their tool list", block?["enabled_tools"] as? [String] == ["get_shop"])
    check(
      "while the credential is rewritten",
      (block?["http_headers"] as? [String: Any])?["Authorization"] as? String == "Bearer new")

    let float = text + "\ntool_timeout_sec = 60.5\n"
    var refused = false
    if let floatDoc = scanned(float) {
      do { _ = try ClientWiringMerge.carried(floatDoc, upserting: fresh) } catch { refused = true }
    }
    check("a value it cannot read back is refused, not dropped", refused)

    // A readable sibling under the same parent once hid an unreadable one: the merged entry
    // held `tools`, so the float beside `get_shop` was dropped rather than refused.
    for (label, extra) in [
      (
        "a float beside a readable dotted sibling",
        "\ntools.get_shop = \"keep\"\ntools.timeout = 1.5\n"
      ),
      (
        "a float beside a string in a subtable of ours",
        "\n[mcp_servers.shopify.tools.get_shop]\napproval = \"never\"\nweight = 2.5\n"
      ),
    ] {
      var refusedHere = false
      if let doc = scanned(text + extra) {
        do { _ = try ClientWiringMerge.carried(doc, upserting: fresh) } catch { refusedHere = true }
      }
      check("\(label) is refused, not dropped", refusedHere)
    }
  }

  /// What it refuses, and why a refusal is enough: every write path begins with
  /// a read, so a scan that throws is a client that cannot be written to.
  static func tomlRefusesShapesItCannotSplice() {
    print("\nShapes this refuses rather than guesses at")
    func refuses(_ label: String, _ text: String) {
      var threw = false
      do { _ = try WiringTOML.scan(text) } catch { threw = true }
      check(label, threw)
    }

    refuses("a dotted key under [mcp_servers]", "[mcp_servers]\nfoo.command = \"/bin/foo\"\n")
    refuses("an array of tables", "[[mcp_servers.foo]]\ncommand = \"/bin/foo\"\n")
    refuses("an unterminated multi-line string", "a = \"\"\"\nnever closed\n")
    refuses("an unterminated single-line string", "[mcp_servers.a]\ncommand = \"/bin/a\n")
    refuses("an unclosed table header", "[mcp_servers.a\n")
    refuses("trailing junk after a header", "[mcp_servers.a] oops\n")
    refuses("a key with no value", "[mcp_servers.a]\ncommand\n")
    refuses("an unclosed inline table", "[mcp_servers]\nfoo = { command = \"/bin/foo\"\n")
    // Legal TOML 1.0: an array inside an inline table may span lines. Each
    // server under a bare [mcp_servers] was recorded as one line, so a wire
    // landed inside the array and an unwire left its tail behind.
    refuses(
      "a server under [mcp_servers] whose value spans lines",
      "[mcp_servers]\nfoo = { command = \"npx\", args = [\n  \"-y\",\n  \"pkg\"\n] }\n")
    // Invisible to the scanner, so nothing named the server and the write
    // appended a [mcp_servers.<name>] table that reopens a table already
    // defined: invalid TOML, and Codex then reads none of the file.
    refuses(
      "mcp_servers as an inline table at the top of the file",
      "model = \"o3\"\nmcp_servers = { foo = { command = \"/bin/foo\" } }\n")
    refuses(
      "a dotted mcp_servers key at the top of the file",
      "mcp_servers.foo.command = \"/bin/foo\"\n")
    check(
      "while a key called mcp_servers inside some other table is somebody else's",
      scanned("[profiles.work]\nmcp_servers = 1\n") != nil)

    check(
      "non-UTF-8 bytes are refused by name",
      {
        let url = FileManager.default.temporaryDirectory
          .appendingPathComponent("bastion-check-\(UUID().uuidString).toml")
        try? Data([0xFF, 0xFE, 0x00]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
          _ = try WiringTOML.read(url)
          return false
        } catch {
          return true
        }
      }())

    check(
      "a refusal names the line, because the remedy is a person looking at it",
      {
        do {
          _ = try WiringTOML.scan("model = \"x\"\n[mcp_servers]\nfoo.bar = 1\n")
          return false
        } catch {
          return error.localizedDescription.contains("line 3")
        }
      }())
  }

  /// What Bastion writes into a TOML config, in the shape Codex reads.
  ///
  /// No `type` key: Codex has none, a `url` implies streamable HTTP, and
  /// `http_headers` takes a literal — which is the fact that makes wiring it
  /// possible at all, since `bearer_token_env_var` names an environment
  /// variable Bastion has no way to set.
  static func tomlEntry(_ id: String, profile: String = "prod", token: String = "tok")
    -> [String: Any]
  {
    [
      "url": "http://127.0.0.1:\(port)/s/\(profile)/\(id)",
      "http_headers": ["Authorization": "Bearer \(token)"],
    ]
  }

  static func tomlEntries(_ ids: [String] = ["shopify", "stripe"]) -> [String: [String: Any]] {
    Dictionary(uniqueKeysWithValues: ids.map { ($0, tomlEntry($0)) })
  }

  static func wire(_ text: String, _ ids: [String] = ["shopify", "stripe"]) -> String? {
    guard let doc = scanned(text) else { return nil }
    return WiringTOML.spliced(doc, removing: [], upserting: tomlEntries(ids))
  }

  static func unwire(_ text: String, _ ids: [String] = ["shopify", "stripe"]) -> String? {
    guard let doc = scanned(text) else { return nil }
    return WiringTOML.spliced(doc, removing: Set(ids), upserting: [:])
  }

  /// The headline claim: a wire adds lines and changes none.
  static func tomlSpliceLeavesEveryOtherByteAlone() {
    print("\nA TOML splice leaves every other byte alone")
    guard let wired = wire(codexConfig) else { return check("it wires", false) }

    // Stated as a subtraction rather than a comparison of parsed values: take
    // our blocks back out and the file must be what it was, to the byte.
    check("taking our blocks back out gives the original", unwire(wired) == codexConfig)
    check("it is strictly longer", wired.count > codexConfig.count)
    check(
      "and every original line is still in it, in order",
      {
        var rest = Substring(wired)
        for line in codexConfig.split(separator: "\n") where !line.isEmpty {
          guard let found = rest.range(of: line) else { return false }
          rest = rest[found.upperBound...]
        }
        return true
      }())

    // Line endings and whitespace on lines nobody touched.
    let crlf =
      "model = \"x\"\r\n\r\n[mcp_servers.a]\r\nurl = \"http://a/\"\r\n\r\n[other]\r\nk = 1\r\n"
    guard let wiredCRLF = wire(crlf) else { return check("CRLF wires", false) }
    check("a CRLF file stays CRLF", !wiredCRLF.contains("\n\n") || wiredCRLF.contains("\r\n\r\n"))
    check("our own blocks use its line ending", wiredCRLF.contains("[mcp_servers.shopify]\r\n"))
    check("and it round-trips", unwire(wiredCRLF) == crlf)

    let ragged = "\u{FEFF}model\t=  \"x\"   \n\n[mcp_servers.a]\nurl = \"http://a/\"\n"
    guard let wiredRagged = wire(ragged) else { return check("a ragged file wires", false) }
    check("a byte-order mark survives", wiredRagged.hasPrefix("\u{FEFF}"))
    check("tabs and alignment inside a line survive", wiredRagged.contains("model\t=  \"x\"   \n"))
    check("and it round-trips", unwire(wiredRagged) == ragged)
  }

  /// Comments are the thing a serialiser would have eaten, so they get their
  /// own section.
  static func tomlKeepsComments() {
    print("\nComments in a TOML config survive both directions")
    let text = """
      # the top of somebody's file
      model = "x"

      # above the servers
      [mcp_servers.node_repl]
      # inside the block
      command = "/bin/node"  # and trailing

      # this one belongs to the table below, not the one above
      [other]
      k = 1

      """
    guard let wired = wire(text), let back = unwire(wired) else {
      return check("it wires", false)
    }
    for comment in [
      "# the top of somebody's file", "# above the servers", "# inside the block",
      "# and trailing", "# this one belongs to the table below",
    ] {
      check("kept through a wire: \(comment)", wired.contains(comment))
    }
    check("and an unwire gives the file back exactly", back == text)

    // The span rule that makes the last one work: a block ends at its last
    // meaningful line, so the comment under it is the next table's.
    let removed = unwire(wired, ["node_repl"])
    check(
      "removing a foreign entry leaves the comment below it",
      removed?.contains("# this one belongs to the table below") == true)
    check("but takes the entry", removed?.contains("[mcp_servers.node_repl]") == false)
  }

  /// Writing the same thing twice must be a no-op, and writing then removing
  /// must be a round trip. Both are about blank lines, which is why they are
  /// checked to the byte rather than by parsing.
  static func tomlWireIsIdempotent() {
    print("\nWiring a TOML config twice changes nothing the second time")
    for (label, text) in [
      ("the realistic file", codexConfig),
      ("no servers at all", "model = \"x\"\n"),
      ("an empty file", ""),
      ("a trailing blank line", "[other]\nk = 1\n\n"),
      ("servers last in the file", "[other]\nk = 1\n\n[mcp_servers.a]\nurl = \"http://a/\"\n"),
      (
        "no blank line before the next table",
        "[mcp_servers.a]\nurl = \"http://a/\"\n[other]\nk = 1\n"
      ),
    ] {
      guard let once = wire(text), let twice = wire(once) else {
        check("\(label): it wires", false)
        continue
      }
      check("\(label): wiring twice is the same file", once == twice)
      check("\(label): wire then unwire is the original", unwire(once) == text)
      check(
        "\(label): ten rounds accumulate nothing",
        {
          var current = text
          for _ in 0..<10 {
            guard let up = wire(current), let down = unwire(up) else { return false }
            current = down
          }
          return current == text
        }())
    }

    check(
      "unwiring a file that holds none of ours writes nothing new",
      unwire(codexConfig) == codexConfig)

    // The one case that cannot round-trip exactly, stated rather than glossed:
    // a file with no final newline has to gain one before anything can be
    // appended, and an unwire has no way to know that newline was ours.
    check(
      "a file with no final newline comes back with one, and nothing else added",
      unwire(wire("model = \"x\"") ?? "") == "model = \"x\"\n")
  }

  static func tomlInsertionPointAndBlankLines() {
    print("\nWhere a TOML block lands, and the blank lines around it")

    // Grouped with the servers already there, not appended past unrelated
    // tables -- which is also what makes a second wire land in the same place.
    guard let wired = wire(codexConfig) else { return check("it wires", false) }
    let lines = wired.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let ours = lines.firstIndex(of: "[mcp_servers.shopify]") ?? -1
    let lastForeign = lines.firstIndex(of: "enabled = false") ?? -1
    let nextTable = lines.firstIndex(of: "[shell_environment_policy.set]") ?? -1
    check("our block goes after the servers already there", ours > lastForeign)
    check("and before the unrelated table below them", ours < nextTable)
    check(
      "with exactly one blank line above it", lines[ours - 1].isEmpty && !lines[ours - 2].isEmpty)
    check(
      "and exactly one between two of our blocks",
      {
        guard let second = lines.firstIndex(of: "[mcp_servers.stripe]") else { return false }
        return lines[second - 1].isEmpty && !lines[second - 2].isEmpty
      }())

    check(
      "a file with no servers gets them at the end",
      wire("model = \"x\"\n")?.hasSuffix(
        "[mcp_servers.stripe]\n"
          + "url = \"http://127.0.0.1:\(port)/s/prod/stripe\"\n"
          + "http_headers = { Authorization = \"Bearer tok\" }\n") == true)
    check(
      "an empty file gets them and nothing else",
      wire("")?.hasPrefix("[mcp_servers.shopify]\n") == true)
    check(
      "a file with no final newline gains exactly one",
      {
        guard let out = wire("model = \"x\"") else { return false }
        return out.hasPrefix("model = \"x\"\n\n[mcp_servers.") && out.hasSuffix("}\n")
      }())
    // The block brings its own blank line even when one is already there. The
    // cost is a second blank line in that one case; the gain is that an unwire
    // gives back the blank line the user wrote instead of eating it.
    check(
      "a block always brings its own blank line",
      wire("model = \"x\"\n\n")?.contains("model = \"x\"\n\n\n[mcp_servers.") == true)
    check(
      "which the unwire takes back, leaving theirs",
      unwire(wire("model = \"x\"\n\n") ?? "") == "model = \"x\"\n\n")
  }

  /// Rendering is only ever pointed at Bastion's own shape, so this checks that
  /// shape and the escaping it has to survive.
  static func tomlRendersOnlyOurOwnShape() {
    print("\nWhat a rendered TOML block says")
    let block = WiringTOML.render(
      name: "stripe", entry: tomlEntry("stripe"), newline: "\n")
    check("it is a table header for the server", block.hasPrefix("[mcp_servers.stripe]\n"))
    check(
      "the url comes first, because that is what a reader wants",
      {
        let lines = block.split(separator: "\n")
        return lines.count > 1 && lines[1].hasPrefix("url = ")
      }())
    check("the headers are an inline table", block.contains("http_headers = { Authorization ="))
    check("and there is no type key, because Codex has none", !block.contains("type"))

    // Re-reading our own output is the only round trip that has to hold.
    let doc = scanned(block)
    check("it re-scans to one server", names(doc) == ["stripe"])
    check(
      "with the url it was given",
      (doc?.tables["stripe"]?.value["url"] as? String)
        == "http://127.0.0.1:\(port)/s/prod/stripe")
    check(
      "and the header it was given",
      ((doc?.tables["stripe"]?.value["http_headers"] as? [String: Any])?["Authorization"]
        as? String) == "Bearer tok")
    check("which reads as ours", ClientWiringMerge.isOurs(doc?.tables["stripe"]?.value))
    check(
      "and reaches the right profile and server",
      {
        guard let target = ClientWiringMerge.target(of: doc?.tables["stripe"]?.value) else {
          return false
        }
        return target.profile == "prod" && target.server == "stripe"
      }())

    // A token is a secret Bastion did not choose the alphabet of.
    let hostile = "a\"b\\c\nd\te"
    let escaped = WiringTOML.render(
      name: "a", entry: ["url": "http://x/", "http_headers": ["Authorization": hostile]],
      newline: "\n")
    check(
      "a token holding a quote, a backslash and a newline round-trips",
      ((scanned(escaped)?.tables["a"]?.value["http_headers"] as? [String: Any])?["Authorization"]
        as? String) == hostile)

    // A Character is a grapheme, and "\r\n" is ONE, so a switch over
    // characters matched neither "\n" nor "\r" and wrote a raw line break
    // into a basic string. TOML also requires DEL escaped.
    let crlf = "a\r\nb\u{7F}c"
    let broken = WiringTOML.render(
      name: "a", entry: ["url": "http://x/", "http_headers": ["Authorization": crlf]],
      newline: "\n")
    check(
      "a CRLF and a DEL in a value round-trip",
      ((scanned(broken)?.tables["a"]?.value["http_headers"] as? [String: Any])?["Authorization"]
        as? String) == crlf)
    check("and DEL is escaped", !broken.unicodeScalars.contains("\u{7F}"))

    let odd = WiringTOML.render(name: "my server", entry: ["url": "http://x/"], newline: "\n")
    check("a name needing quotes is quoted", odd.hasPrefix("[mcp_servers.\"my server\"]"))
    check("and comes back unquoted", scanned(odd)?.tables["my server"] != nil)
  }

  static func tomlNeverRewritesAHandWrittenEntry() {
    print("\nA hand-written TOML entry is never re-rendered")
    guard let doc = scanned(codexConfig) else { return check("it scans", false) }
    // One contiguous run of its lines: the table's own span. Its subtable is a
    // second span with a blank line between, checked separately below.
    let foreign =
      (doc.tables["node_repl"]?.ranges.first.map { $0.map { line(doc, $0) }.joined() })
      ?? ""
    check("there is something to preserve", foreign.contains("startup_timeout_sec = 120"))

    for (label, output) in [
      ("a wire", wire(codexConfig)),
      ("an unwire of ours", unwire(wire(codexConfig) ?? "")),
      ("removing a different entry", unwire(codexConfig, ["computer-use"])),
    ] {
      check("\(label) leaves it byte-identical", output?.contains(foreign) == true)
      check(
        "\(label) leaves its subtable alone too",
        output?.contains("[mcp_servers.node_repl.env]\nCODEX_HOME = \"/Users/olivier/.codex\"")
          == true)
    }

    // Removing it takes both its spans -- the table and its subtable -- and
    // nothing else.
    guard let removed = unwire(codexConfig, ["node_repl"]) else {
      return check("it removes", false)
    }
    check("the table is gone", !removed.contains("[mcp_servers.node_repl]"))
    check("its subtable went with it", !removed.contains("[mcp_servers.node_repl.env]"))
    check("and its values with that", !removed.contains("CODEX_HOME"))
    check("the other server is untouched", removed.contains("[mcp_servers.computer-use]"))
    check(
      "and so is everything that is not a server",
      removed.contains("[shell_environment_policy.set]"))
    check("including the prose above them", removed.contains("- A # here is prose, not a comment"))
  }

  /// The TOML-specific catastrophe, checked over every fixture: a name written
  /// twice is not a lost entry, it is a file Codex cannot parse at all.
  static func tomlDuplicateKeyIsImpossible() {
    print("\nA splice can never write a name twice")
    let fixtures = [
      "the realistic file": codexConfig,
      "an empty file": "",
      "no servers": "model = \"x\"\n",
      "a parent table": "[mcp_servers]\nshopify = { command = \"/bin/theirs\" }\n",
      "one of ours already there":
        "[mcp_servers.shopify]\nurl = \"http://127.0.0.1:\(port)/s/prod/shopify\"\n",
      "one of ours under a stale port":
        "[mcp_servers.shopify]\nurl = \"http://127.0.0.1:9999/s/prod/shopify\"\n",
    ]
    for (label, text) in fixtures.sorted(by: { $0.key < $1.key }) {
      guard let doc = scanned(text) else {
        check("\(label): it scans", false)
        continue
      }
      // Write over everything, including a key somebody else owns -- the shape
      // `force` produces, and the one most able to duplicate a name.
      let out = WiringTOML.spliced(doc, removing: [], upserting: tomlEntries())
      guard let rescanned = scanned(out) else {
        check("\(label): the result still scans", false)
        continue
      }
      check("\(label): the result still scans", true)
      var headers = 0
      for raw in out.split(separator: "\n", omittingEmptySubsequences: false)
      where raw.hasPrefix("[mcp_servers.shopify]") {
        headers += 1
      }
      check("\(label): the name appears as a header exactly once", headers == 1)
      check(
        "\(label): and the rescan agrees it is one server",
        rescanned.tables["shopify"]?.ranges.count == 1)
      check(
        "\(label): pointing where we put it",
        (rescanned.tables["shopify"]?.value["url"] as? String)
          == "http://127.0.0.1:\(port)/s/prod/shopify")
    }
  }

  /// The byte overload, through the same properties `backupAndNoLitter` asserts
  /// for the JSON one -- because a TOML write goes through it too, and "the
  /// backup is recoverable" is not a claim worth holding on one format only.
  static func tomlBackupAtomicityAndMode() {
    print("\nWriting a TOML config")
    let fm = FileManager.default
    let directory = fm.temporaryDirectory
      .appendingPathComponent("bastion-toml-\(UUID().uuidString)")
    try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }

    let config = directory.appendingPathComponent("config.toml")
    try? codexConfig.write(to: config, atomically: true, encoding: .utf8)

    guard let document = try? WiringTOML.read(config) else {
      return check("the fixture reads back", false)
    }
    let text = WiringTOML.spliced(document, removing: [], upserting: tomlEntries())
    let backup = try? WiringFile.write(
      Data(text.utf8), to: config, backupSuffix: "bastion-backup")

    check("a backup was made", backup != nil)
    check(
      "the backup holds the original bytes",
      (try? String(contentsOf: backup!, encoding: .utf8)) == codexConfig)
    check(
      "the config on disk is the spliced text, to the byte",
      (try? String(contentsOf: config, encoding: .utf8)) == text)
    check(
      "and it reads back with our entries in it",
      names(try? WiringTOML.read(config)) == [
        "computer-use", "node_repl", "shopify", "stripe",
      ])

    let mode = (try? fm.attributesOfItem(atPath: config.path))?[.posixPermissions] as? NSNumber
    check("the written config is 0600 — it now carries a token", mode?.intValue == 0o600)

    let left = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
    check("no .tmp left behind", !left.contains { $0.hasSuffix(".tmp") })
    check("exactly config + backup", left.count == 2)

    // A `~/.codex` that does not exist yet is the ordinary first-run case.
    let fresh = directory.appendingPathComponent("nested/.codex/config.toml")
    let blocks = WiringTOML.spliced(
      WiringTOML.empty, removing: [], upserting: tomlEntries())
    let none = try? WiringFile.write(
      Data(blocks.utf8), to: fresh, backupSuffix: "bastion-backup")
    check("no backup for a file that did not exist", none == nil)
    check("parent directories created", fm.fileExists(atPath: fresh.path))
    check(
      "and the new file is exactly our blocks",
      names(try? WiringTOML.read(fresh)) == ["shopify", "stripe"])
  }

  /// Read-only. Parses a real settings.json, turns the switch on in memory
  /// against an empty config, and asserts every key the user had is
  /// deep-equal after, and that off returns the original bytes when Bastion
  /// added every key it wrote.
  static func realSettingsSurvive(_ url: URL) {
    print("\n\(url.path)")
    guard let data = try? Data(contentsOf: url) else {
      return print("  skip (no file)")
    }
    let doc: ClientSettingsSplice.Document
    do {
      doc = try ClientSettingsSplice.parse(data)
    } catch {
      return check("parses: \(error.localizedDescription)", false)
    }
    check("parses", true)
    let plan = ClientLockdown.plan(claudeConfig: [:], port: port)
    guard
      let on = try? ClientLockdown.enabling(
        current: doc.values, plan: plan, recorded: [], force: true),
      let written = try? ClientSettingsSplice.applying(on.edits, to: data),
      let after = try? ClientSettingsSplice.parse(written)
    else { return check("switches on in memory", false) }
    for (key, value) in doc.values where !ClientLockdown.managedKeys.contains(key) {
      check("'\(key)' survives", deepEqual(value, after.values[key]))
    }
    check(
      "reads as on", ClientLockdown.state(settings: after.values, plan: plan, enabled: true) == .on)
    let addedEverything = on.owned.allSatisfy { doc.values[$0] == nil }
    if addedEverything,
      let off = try? ClientLockdown.disabling(
        current: after.values, recorded: on.owned, force: false),
      let restored = try? ClientSettingsSplice.applying(off, to: written)
    {
      check("on then off is byte-identical", restored == data)
    }
  }

  /// The `wiring-check-real` half for a TOML config.
  ///
  /// Read-only: scanned, spliced in memory and compared. Fixtures only cover
  /// the shapes somebody thought of, and a config.toml that has been lived in
  /// holds the ones nobody would have invented.
  static func realTOMLFileSurvives(_ url: URL) {
    print("\n\(url.path)")
    let document: WiringTOML.Document
    do {
      document = try WiringTOML.read(url)
    } catch {
      return check("it scans (\(error.localizedDescription))", false)
    }
    check("it scans, \(document.lines.count) lines", true)

    let ours = Set(document.tables.filter { ClientWiringMerge.isOurs($0.value.value) }.keys)
    let theirs = document.tables.keys.filter { !ours.contains($0) }.sorted()
    check(
      "\(document.tables.count) servers found, \(theirs.count) of them not ours", true)

    // Every block of ours rewritten in place, the way a rewire does it: the
    // user's own keys carried over, and nothing refused that the app would
    // then fail to write.
    let rewires = Dictionary(
      uniqueKeysWithValues: ours.compactMap { name -> (String, [String: Any])? in
        guard let url = document.tables[name]?.value["url"] as? String else { return nil }
        return (name, ["url": url, "http_headers": ["Authorization": "Bearer tok"]])
      })
    do {
      let carried = try ClientWiringMerge.carried(document, upserting: rewires)
      let rewired = try WiringTOML.scan(
        WiringTOML.spliced(document, removing: [], upserting: carried))
      let kept = rewires.keys.allSatisfy { name in
        let before =
          document.tables[name]?.value.filter {
            !WiringMerge.ownedKeys.contains($0.key)
          } ?? [:]
        let after = rewired.tables[name]?.value ?? [:]
        return before.allSatisfy { deepEqual($0.value, after[$0.key]) }
      }
      check("rewiring all \(rewires.count) of our blocks keeps every key the user added", kept)
    } catch {
      check("rewiring our blocks (\(error.localizedDescription))", false)
    }

    let written = tomlEntries()
    let out = WiringTOML.spliced(document, removing: [], upserting: written)

    // The claim, against a file nobody wrote for a test.
    check(
      "taking our blocks back out gives the file back, to the byte",
      WiringTOML.spliced(
        try! WiringTOML.scan(out), removing: Set(written.keys), upserting: [:])
        == document.text)
    check(
      "wiring it twice changes nothing the second time",
      WiringTOML.spliced(
        try! WiringTOML.scan(out), removing: [], upserting: written) == out)

    let rescanned = try? WiringTOML.scan(out)
    check("the result still scans", rescanned != nil)
    check(
      "every server it held is still there",
      theirs.allSatisfy { rescanned?.tables[$0] != nil })
    check(
      "and says exactly what it said",
      theirs.allSatisfy { deepEqual(document.tables[$0]?.value, rescanned?.tables[$0]?.value) })
    check(
      "no name was written twice",
      rescanned?.tables.values.allSatisfy { $0.ranges.count <= 2 } == true)
    check("our entries were added", written.keys.allSatisfy { rescanned?.tables[$0] != nil })
    check(
      "and read back as ours",
      written.keys.allSatisfy { ClientWiringMerge.isOurs(rescanned?.tables[$0]?.value) })
  }

  /// A merge computed from bytes that have since changed is refused.
  ///
  /// The property `ClientWiring.retryingIfChanged` rests on. It does not close
  /// the race — a process holding its own copy of the whole file still wins —
  /// but it does mean a merge is never landed on top of a change that arrived
  /// while the file was being read. Which matters more here than it would for a
  /// config full of commands: these entries carry a bearer token, so a lost
  /// write leaves a client that reaches the endpoint and fails to authenticate.

  /// The third door into somebody else's config, and the one that has to be
  /// narrowest.
  ///
  /// `unmerged` takes out every entry of ours and `removing(key:)` refuses one
  /// of ours outright; this takes out only the ones no profile serves any more.
  /// The hazard is entirely in what it must NOT claim: `serving` is the set of
  /// profiles that exist, so a caller that computes it from the wrong place —
  /// enabled servers only, or a Debug build's own `profiles.json` — turns this
  /// into a delete-everything button. Every check below is that boundary.
  static func staleEntriesAreOnlyOrphansOfOurs() {
    print("\nStale entries")
    let serving: Set<String> = ["prod/shopify", "prod/keycloak", "olouv/reddit"]
    let servers: [String: Any] = [
      // Ours, and still served.
      "prod-shopify": entry(httpReach("shopify")),
      // Ours, served, but filed under a name the current scheme would not
      // write. A rename is `merged`'s job, not this one's.
      "keycloak": entry(httpReach("keycloak")),
      // Ours, served, pointing at a stale port. That is a `.stale` row with a
      // remedy of its own — Configure rewrites it — and deleting it would be
      // throwing away a working entry to avoid rewriting it.
      "prod-keycloak-old": entry(httpReach("keycloak", port: 8721)),
      // Ours, and served by nothing. The case this exists for.
      "prod-reddit": entry(httpReach("reddit")),
      "checkro-bastion": entry(httpReach("bastion", profile: "checkro")),
      // Ours by shape, but naming no endpoint at all: a bridge entry whose
      // args cannot be read. No rewire can ever repair it.
      "broken-bridge": ["command": bridge, "args": ["--server=shopify"]],
      // Not ours, and pointing at a loopback URL that is nearly the grammar.
      "someone-elses": ["type": "http", "url": "http://127.0.0.1:8720/mcp"],
      "theirs": ["command": "npx", "args": ["-y", "someone-elses-server"]],
    ]

    let stale = ClientWiringMerge.staleEntries(in: servers, serving: serving)
    let keys = stale.map(\.key)

    check("the orphaned profile is named", keys.contains("prod-reddit"))
    check("so is the one from a scratch profile", keys.contains("checkro-bastion"))
    check("and the entry of ours that names no endpoint", keys.contains("broken-bridge"))
    check("a served entry is not stale", !keys.contains("prod-shopify"))
    check("nor is one served under an older key", !keys.contains("keycloak"))
    check("nor is one pointing at the wrong port", !keys.contains("prod-keycloak-old"))
    check("somebody else's loopback URL is untouched", !keys.contains("someone-elses"))
    check("and so is their stdio server", !keys.contains("theirs"))
    check("nothing else was claimed", stale.count == 3)
    check("the list is sorted by key", keys == keys.sorted())
    check(
      "a stale entry carries the endpoint it points at",
      stale.first { $0.key == "prod-reddit" }?.endpoint == "prod/reddit")
    check(
      "and nil where there is none to read",
      stale.first { $0.key == "broken-bridge" }?.endpoint == nil)

    // A profile whose server is switched off still EXISTS, so its entry is not
    // stale. This is the check that stands between the feature and deleting a
    // correct config the moment somebody flips a server off.
    let offServer = ClientWiringMerge.staleEntries(
      in: ["prod-shopify": entry(httpReach("shopify"))], serving: serving)
    check("a switched-off server's profile is still served", offServer.isEmpty)

    let out = ClientWiringMerge.removingStale(
      from: ["mcpServers": servers, "preferences": ["theme": "dark"]],
      rootKey: "mcpServers", serving: serving)
    let after = out["mcpServers"] as? [String: Any] ?? [:]
    check("the orphan is removed", after["prod-reddit"] == nil)
    check("and the scratch-profile entry", after["checkro-bastion"] == nil)
    check("and the unreadable bridge entry", after["broken-bridge"] == nil)
    check("every entry still served survives", after["prod-shopify"] != nil)
    check("including the one under an older key", after["keycloak"] != nil)
    check("including the one at the wrong port", after["prod-keycloak-old"] != nil)
    check("somebody else's entries survive", after["theirs"] != nil)
    check("and their loopback one", after["someone-elses"] != nil)
    check("nothing else was removed", after.count == servers.count - 3)
    check("unrelated top-level keys survive", out["preferences"] != nil)

    // Nothing stale is a no-op rather than a rewrite. `write` refuses a write
    // that changes nothing, so this is what keeps the button from rotating a
    // backup of a file it had nothing to change in.
    let clean: [String: Any] = ["mcpServers": ["prod-shopify": entry(httpReach("shopify"))]]
    let unchanged = ClientWiringMerge.removingStale(
      from: clean, rootKey: "mcpServers", serving: serving)
    check("a config with nothing stale comes back identical", deepEqual(clean, unchanged))

    // The empty set is the shape a caller hands over when no profile exists at
    // all. It must not become a licence to delete: every entry of ours is then
    // stale, which is TRUE, and is why the button is gated on somebody pressing
    // it rather than run unattended.
    let none = ClientWiringMerge.staleEntries(in: servers, serving: [])
    check("with no profiles at all, every entry of ours is stale", none.count == 6)
    check("and still none of somebody else's", !none.map(\.key).contains("theirs"))
  }

  static func staleWriteIsRefused() {
    print("\nRefusing a stale write")
    let fm = FileManager.default
    let directory = fm.temporaryDirectory
      .appendingPathComponent("bastion-stale-\(UUID().uuidString)")
    try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }

    let config = directory.appendingPathComponent("mcp.json")
    try? "{\"theme\":\"dark\"}".write(to: config, atomically: true, encoding: .utf8)

    let before = WiringFile.stamp(of: config)
    let root = (try? WiringFile.readJSON(config)) ?? [:]
    let merged = ClientWiringMerge.merged(
      into: root, rootKey: "mcpServers", entries: entries { httpReach($0) })

    // Somebody else writes between the read and the swap.
    try? "{\"theme\":\"light\",\"numStartups\":9}".write(
      to: config, atomically: true, encoding: .utf8)

    var refused = false
    do {
      _ = try ClientWiringMerge.write(
        merged, to: config, backupSuffix: "bastion-backup", expecting: before)
    } catch WiringFile.WriteError.changedUnderneath(_) {
      refused = true
    } catch {
    }
    check("a changed file is refused", refused)
    let after = (try? WiringFile.readJSON(config)) ?? [:]
    check("their write survived", after["numStartups"] as? Int == 9)
    check("nothing of ours was written", after["mcpServers"] == nil)
    check(
      "and no backup claims otherwise",
      !fm.fileExists(atPath: config.appendingPathExtension("bastion-backup").path))

    // What the second attempt does: stamp the file as it is now, and land.
    let fresh = WiringFile.stamp(of: config)
    let second = try? ClientWiringMerge.write(
      ClientWiringMerge.merged(
        into: (try? WiringFile.readJSON(config)) ?? [:], rootKey: "mcpServers",
        entries: entries { httpReach($0) }),
      to: config, backupSuffix: "bastion-backup", expecting: fresh)
    check("a current stamp writes", second != nil)
    let final = (try? WiringFile.readJSON(config)) ?? [:]
    check("their key is still there", final["numStartups"] as? Int == 9)
    check(
      "and ours arrived",
      (final["mcpServers"] as? [String: Any])?["bastion-shopify"] != nil)

    // A config that does not exist yet is a precondition of its own — the
    // first-run case, where a client writing one in the window is exactly what
    // must not be flattened.
    let unborn = directory.appendingPathComponent("nothing-here.json")
    let absent = WiringFile.stamp(of: unborn)
    check("a missing file stamps as absent", absent == .absent)
    try? "{\"mcpServers\":{\"theirs\":{\"command\":\"npx\"}}}".write(
      to: unborn, atomically: true, encoding: .utf8)
    var caught = false
    do {
      _ = try ClientWiringMerge.write(
        ["mcpServers": [:]], to: unborn, backupSuffix: "bastion-backup", expecting: absent)
    } catch WiringFile.WriteError.changedUnderneath(_) {
      caught = true
    } catch {
    }
    check("a file created in the window is refused", caught)
    check(
      "and the file it created is untouched",
      ((try? WiringFile.readJSON(unborn))?["mcpServers"] as? [String: Any])?["theirs"]
        != nil)
  }

  /// The same refusal on the byte overload, which is the path a Codex write
  /// takes.
  ///
  /// Not a duplicate of the JSON check: this is the client whose own row says
  /// the ChatGPT app rewrites `config.toml` on launch, so it is the one where
  /// the window is known to be entered rather than merely possible.
  static func tomlStaleWriteIsRefused() {
    print("\nRefusing a stale TOML write")
    let fm = FileManager.default
    let directory = fm.temporaryDirectory
      .appendingPathComponent("bastion-toml-stale-\(UUID().uuidString)")
    try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }

    let config = directory.appendingPathComponent("config.toml")
    try? codexConfig.write(to: config, atomically: true, encoding: .utf8)

    let before = WiringFile.stamp(of: config)
    guard let document = try? WiringTOML.read(config) else {
      return check("the fixture reads back", false)
    }
    let text = WiringTOML.spliced(document, removing: [], upserting: tomlEntries())

    // The ChatGPT app rewrites the file while the splice is being computed.
    let theirs = codexConfig + "\n[mcp_servers.something_new]\ncommand = \"npx\"\n"
    try? theirs.write(to: config, atomically: true, encoding: .utf8)

    var refused = false
    do {
      _ = try WiringFile.write(
        Data(text.utf8), to: config, backupSuffix: "bastion-backup", expecting: before)
    } catch WiringFile.WriteError.changedUnderneath(_) {
      refused = true
    } catch {
    }
    check("a changed config.toml is refused", refused)
    check(
      "their table survived, to the byte",
      (try? String(contentsOf: config, encoding: .utf8)) == theirs)
    check(
      "and the splice that would have dropped it never landed",
      names(try? WiringTOML.read(config)) == [
        "computer-use", "node_repl", "something_new",
      ])
  }

  // MARK: - Workspaces: folder resolution

  /// A filesystem made of a set of directories and a map of files, so
  /// resolution can be driven through every shape without touching the disk.
  struct FakeFS: WorkspaceFileSystem {
    var directories: Set<String>
    var files: [String: String] = [:]
    /// Symlinked directories, link to target, applied by `canonical` the way
    /// `realpath` would.
    var links: [String: String] = [:]

    func isDirectory(_ path: String) -> Bool { directories.contains(path) }
    func isFile(_ path: String) -> Bool { files[path] != nil }
    func contents(_ path: String) -> String? { files[path] }
    func children(_ path: String) -> [String] {
      let prefix = path == "/" ? "/" : path + "/"
      let names = directories.union(files.keys).compactMap { candidate -> String? in
        guard candidate.hasPrefix(prefix) else { return nil }
        let rest = candidate.dropFirst(prefix.count)
        guard !rest.isEmpty, !rest.contains("/") else { return nil }
        return String(rest)
      }
      return names.sorted()
    }
    func canonical(_ path: String) -> String {
      let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
      for (link, target) in links where trimmed == link || trimmed.hasPrefix(link + "/") {
        return target + trimmed.dropFirst(link.count)
      }
      return trimmed
    }
  }

  /// Every ancestor of every path, so a fixture only has to name the leaves.
  static func tree(_ leaves: [String], files: [String: String] = [:]) -> FakeFS {
    var directories: Set<String> = ["/"]
    for leaf in leaves + files.keys.map({ ($0 as NSString).deletingLastPathComponent }) {
      var path = leaf
      while path != "/" && !path.isEmpty {
        directories.insert(path)
        path = (path as NSString).deletingLastPathComponent
      }
    }
    return FakeFS(directories: directories, files: files)
  }

  static func workspaceResolution() {
    print("\nWorkspaces: folder resolution")
    let fs = tree(
      [
        "/w/rgis/api/.git", "/w/rgis/api/src/deep",
        "/w/rgis/infra/.git",
        "/w/rgis/clients/acme/web/.git",
        "/w/rgis/a/b/c/d/too-deep/.git",
        "/w/rgis/.hidden/secret/.git",
        "/w/rgis/node_modules/pkg/.git",
        "/w/rgis/api/vendor/nested/.git",
        "/w/rgis/api/.claude/worktrees/feat",
        "/w/rgis/api/.git/worktrees/feat",
        "/w/rgis/api/.git/modules/lib",
        "/w/rgis/api/lib",
        "/w/wt/feature",
        "/w/plain/notes",
        "/w/rgis/assets/img",
      ],
      files: [
        "/w/rgis/api/.claude/worktrees/feat/.git": "gitdir: /w/rgis/api/.git/worktrees/feat\n",
        "/w/wt/feature/.git": "gitdir: /w/rgis/infra/.git/worktrees/feature\n",
        "/w/rgis/api/lib/.git": "gitdir: ../.git/modules/lib\n",
      ])

    check(
      "a repository root is its own key",
      WorkspaceScope.projectKey(containing: "/w/rgis/api", fs: fs) == "/w/rgis/api")
    check(
      "a subfolder resolves to the repository root",
      WorkspaceScope.projectKey(containing: "/w/rgis/api/src/deep", fs: fs) == "/w/rgis/api")
    check(
      "a worktree under .claude/worktrees resolves to the main repository",
      WorkspaceScope.projectKey(containing: "/w/rgis/api/.claude/worktrees/feat", fs: fs)
        == "/w/rgis/api")
    check(
      "a worktree elsewhere resolves to its main repository",
      WorkspaceScope.projectKey(containing: "/w/wt/feature", fs: fs) == "/w/rgis/infra")
    check(
      "a submodule is keyed by its own folder",
      WorkspaceScope.projectKey(containing: "/w/rgis/api/lib", fs: fs) == "/w/rgis/api/lib")
    check(
      "a folder in no repository has no containing key",
      WorkspaceScope.projectKey(containing: "/w/plain/notes", fs: fs) == nil)
    check(
      "a trailing slash is ignored",
      WorkspaceScope.projectKey(containing: "/w/rgis/api/", fs: fs) == "/w/rgis/api")

    let parent = WorkspaceScope.projectKeys(for: ["/w/rgis"], fs: fs)
    check("a parent folder is itself a key", parent.contains("/w/rgis"))
    check(
      "and every repository under it within three levels",
      parent.isSuperset(of: ["/w/rgis/api", "/w/rgis/infra", "/w/rgis/clients/acme/web"]))
    check("but nothing deeper than three levels", !parent.contains("/w/rgis/a/b/c/d/too-deep"))
    check(
      "hidden folders and node_modules are skipped",
      !parent.contains("/w/rgis/.hidden/secret") && !parent.contains("/w/rgis/node_modules/pkg"))
    check(
      "the scan does not descend into a repository", !parent.contains("/w/rgis/api/vendor/nested"))
    check("a plain folder with a repository below it is a key", parent.contains("/w/rgis/clients"))
    check("and so is each plain folder on the way down", parent.contains("/w/rgis/clients/acme"))
    check(
      "a plain folder whose repository is past the depth limit is not",
      !parent.contains("/w/rgis/a") && !parent.contains("/w/rgis/a/b"))
    check("a plain folder with no repository below it is not", !parent.contains("/w/rgis/assets"))
    check("exactly those keys", parent.count == 6)

    check(
      "a folder inside a repository yields only that repository",
      WorkspaceScope.projectKeys(for: ["/w/rgis/api/src"], fs: fs) == ["/w/rgis/api"])
    check(
      "a folder that does not exist yields nothing",
      WorkspaceScope.projectKeys(for: ["/w/gone"], fs: fs).isEmpty)
    check(
      "a folder with no repositories is an exact key",
      WorkspaceScope.projectKeys(for: ["/w/plain"], fs: fs) == ["/w/plain"])
    // The real disk, for the one thing a fixture cannot say: which spelling a
    // symlinked path comes back in. `URL.resolvingSymlinksInPath()` turns
    // `/private/tmp` into `/tmp`, and Claude Code keys by the `/private` form.
    check(
      "the local filesystem keeps /private, as Claude Code does",
      LocalWorkspaceFileSystem().canonical("/tmp") == "/private/tmp")

    // A repository the scan finds through a symlink. Claude Code keys a project
    // by the physical path its process runs in, so a block filed under the
    // link's spelling is one it never reads.
    var linked = tree(["/w/links/api/.git", "/real/api/.git", "/real/main/.git/worktrees/wt"])
    linked.links = ["/w/links/api": "/real/api", "/w/links/wt": "/real/wt"]
    linked.directories.insert("/w/links/wt")
    linked.files["/w/links/wt/.git"] = "gitdir: /w/links/main/.git/worktrees/wt\n"
    linked.links["/w/links/main"] = "/real/main"
    let resolved = WorkspaceScope.projectKeys(for: ["/w/links"], fs: linked)
    check("a symlinked repository is keyed by its real path", resolved.contains("/real/api"))
    check("not by the link", !resolved.contains("/w/links/api"))
    check(
      "and a worktree reached through one names its real main repository",
      resolved.contains("/real/main") && !resolved.contains("/w/links/main"))
  }

  // MARK: - The sidebar

  /// The selection lives in `@AppStorage` as a string, so every pane has to
  /// come back from its raw value as itself.
  static func mainPaneRawValues() {
    print("\nMain window: pane raw values")
    let panes: [MainPane] = [
      .server("ovh"), .client("claude-code"), .running, .stats, .log, .chat,
      .workspace("rgis"), .scopedServer(workspace: "rgis", server: "ovh"),
    ]
    for pane in panes {
      check("\(pane.rawValue) round-trips", MainPane(rawValue: pane.rawValue) == pane)
    }
    check("a workspace pane", MainPane.workspace("rgis").rawValue == "workspace:rgis")
    check(
      "a server in a workspace",
      MainPane.scopedServer(workspace: "rgis", server: "ovh").rawValue
        == "scoped-server:rgis/ovh")
    for raw in ["scoped-server:rgis", "scoped-server:/ovh", "scoped-server:rgis/", "workspace:"] {
      check("\(raw) is refused", MainPane(rawValue: raw) == nil)
    }
    check("a server pane names its server", MainPane.server("ovh").serverID == "ovh")
    check(
      "so does a server in a workspace",
      MainPane.scopedServer(workspace: "rgis", server: "ovh").serverID == "ovh")
    check("nothing else does", MainPane.workspace("rgis").serverID == nil)
  }

  static let sidebarServers = ["bastion", "ovh", "x", "shopify", "fresh"]
  static let sidebarProfiles: [(id: String, serverID: String)] = [
    ("local/bastion", "bastion"), ("mgcrea/ovh", "ovh"), ("rgis/ovh", "ovh"),
    ("mgcrea/x", "x"), ("risingpaw/x", "x"), ("prod/shopify", "shopify"),
  ]
  static let sidebarWorkspaces = [
    Workspace(name: "rgis", folders: ["/r"], profiles: ["gone/npm", "rgis/ovh"]),
    Workspace(name: "apps", folders: ["/a"], profiles: ["risingpaw/x"]),
    Workspace(name: "empty", folders: ["/e"], profiles: []),
  ]

  static func workspaceSidebarSections() {
    print("\nSidebar: sections")
    let plain = WorkspaceSidebar.sections(
      servers: sidebarServers, profiles: sidebarProfiles, workspaces: [])
    check("no workspaces is one Servers section", plain.map(\.kind) == [.servers])
    check(
      "holding every server in order", plain.first?.rows.map(\.serverID) == sidebarServers)
    check(
      "with no captions and plain server panes",
      plain.first?.rows.allSatisfy { $0.caption == nil && $0.pane == .server($0.serverID) }
        == true)

    let sections = WorkspaceSidebar.sections(
      servers: sidebarServers, profiles: sidebarProfiles, workspaces: sidebarWorkspaces)
    check(
      "a section per workspace by name, then Everywhere",
      sections.map(\.kind) == [
        .workspace("apps"), .workspace("empty"), .workspace("rgis"), .everywhere,
      ])
    func section(_ kind: ServerSectionKind) -> ServerSection? {
      sections.first { $0.kind == kind }
    }
    func row(_ kind: ServerSectionKind, _ server: String) -> ServerRow? {
      section(kind)?.rows.first { $0.serverID == server }
    }
    let rgisOVH = row(.workspace("rgis"), "ovh")
    check("a workspace holds the server of its profile", rgisOVH?.profileIDs == ["rgis/ovh"])
    check("a split server names its profile there", rgisOVH?.caption == "rgis")
    check(
      "and its row opens the server in that workspace",
      rgisOVH?.pane == .scopedServer(workspace: "rgis", server: "ovh"))
    check("a missing profile id puts nothing in", section(.workspace("rgis"))?.rows.count == 1)
    let everywhereOVH = row(.everywhere, "ovh")
    check("its other profile stays in Everywhere", everywhereOVH?.profileIDs == ["mgcrea/ovh"])
    check("named there too", everywhereOVH?.caption == "mgcrea")
    check("with a plain server pane", everywhereOVH?.pane == .server("ovh"))
    check("an empty workspace is still a section", section(.workspace("empty"))?.rows == [])
    let fresh = row(.everywhere, "fresh")
    check(
      "a server with no profile is in Everywhere", fresh != nil && fresh?.profileIDs == [])
    check("with no caption", fresh?.caption == nil)
    check("a server in one section has no caption", row(.everywhere, "shopify")?.caption == nil)
    check(
      "Everywhere keeps server order",
      section(.everywhere)?.rows.map(\.serverID) == ["bastion", "ovh", "x", "shopify", "fresh"])

    let twice = WorkspaceSidebar.sections(
      servers: sidebarServers, profiles: sidebarProfiles,
      workspaces: [
        Workspace(name: "rgis", folders: [], profiles: ["prod/shopify"]),
        Workspace(name: "apps", folders: [], profiles: ["prod/shopify"]),
      ])
    check(
      "a profile in two workspaces shows in both",
      twice.filter { $0.rows.contains { $0.serverID == "shopify" } }.map(\.kind) == [
        .workspace("apps"), .workspace("rgis"),
      ])

    let allScoped = WorkspaceSidebar.sections(
      servers: ["ovh"], profiles: [("rgis/ovh", "ovh")],
      workspaces: [Workspace(name: "rgis", folders: [], profiles: ["rgis/ovh"])])
    check(
      "Everywhere is present even when empty",
      allScoped.last?.kind == .everywhere && allScoped.last?.rows == [])
  }

  static func sidebarSearch() {
    print("\nSidebar: search")
    let sections = WorkspaceSidebar.sections(
      servers: sidebarServers, profiles: sidebarProfiles, workspaces: sidebarWorkspaces)
    let names = ["ovh": "OVHcloud", "shopify": "Shopify Admin", "fresh": "Café"]
    func panes(_ query: String) -> [MainPane] {
      WorkspaceSidebar.filtered(sections, query: query) { names[$0] }.flatMap(\.rows).map(\.pane)
    }
    let blank = WorkspaceSidebar.filtered(sections, query: "  ") { names[$0] }
    check(
      "a blank query keeps every section, empty ones too",
      blank.map(\.kind) == sections.map(\.kind) && blank.map(\.rows) == sections.map(\.rows))
    check("a name matches, whatever its case", panes("aDMIN") == [.server("shopify")])
    check("or its accents", panes("cafe") == [.server("fresh")])
    check("an id matches when the name does not", panes("fresh") == [.server("fresh")])
    check(
      "a split server is found in each section",
      panes("ovhcloud") == [.scopedServer(workspace: "rgis", server: "ovh"), .server("ovh")])
    check(
      "a profile finds only the row that holds it",
      panes("rgis") == [.scopedServer(workspace: "rgis", server: "ovh")])
    check("every word has to match", panes("cloud mgcrea") == [.server("ovh")])
    check(
      "sections with no match go",
      WorkspaceSidebar.filtered(sections, query: "admin") { names[$0] }.map(\.kind)
        == [.everywhere])
    check("no match is no section", panes("nothing").isEmpty)
  }

  static func workspaceMoves() {
    print("\nSidebar: moving profiles")
    func profiles(_ workspaces: [Workspace], _ name: String) -> [String]? {
      workspaces.first { $0.name == name }?.profiles
    }
    let w = sidebarWorkspaces
    let joined = WorkspaceScope.moving(["mgcrea/ovh"], from: nil, to: "rgis", in: w)
    check(
      "Everywhere to a workspace adds it, sorted",
      profiles(joined, "rgis") == ["gone/npm", "mgcrea/ovh", "rgis/ovh"])
    let across = WorkspaceScope.moving(["rgis/ovh"], from: "rgis", to: "apps", in: w)
    check(
      "one workspace to another moves it",
      profiles(across, "rgis") == ["gone/npm"]
        && profiles(across, "apps") == ["risingpaw/x", "rgis/ovh"].sorted())

    var both = w
    both[1].profiles.append("rgis/ovh")
    let home = WorkspaceScope.moving(["rgis/ovh"], from: "rgis", to: nil, in: both)
    check(
      "to Everywhere takes it out of every workspace",
      !home.contains { $0.profiles.contains("rgis/ovh") })

    check(
      "aMoveWithinOneSectionChangesNothing",
      WorkspaceScope.moving(["rgis/ovh"], from: "rgis", to: "rgis", in: w) == w
        && WorkspaceScope.moving(["prod/shopify"], from: nil, to: nil, in: w) == w)

    let left = WorkspaceScope.moving(["rgis/ovh"], from: "rgis", to: "empty", in: both)
    check(
      "movingFromOneOfTwoWorkspacesLeavesTheOther",
      profiles(left, "apps")?.contains("rgis/ovh") == true
        && profiles(left, "empty") == ["rgis/ovh"]
        && profiles(left, "rgis")?.contains("rgis/ovh") == false)

    check(
      "a move to a workspace that does not exist changes nothing",
      WorkspaceScope.moving(["rgis/ovh"], from: "rgis", to: "nope", in: w) == w)
    check(
      "adding a profile already there does not repeat it",
      profiles(WorkspaceScope.moving(["rgis/ovh"], from: nil, to: "rgis", in: w), "rgis")
        == ["gone/npm", "rgis/ovh"])
  }

  static func collapsedServerSections() {
    print("\nSidebar: collapsed sections")
    check("nothing stored is nothing collapsed", CollapsedServerSections.decode("").isEmpty)
    check(
      "unknown keys are kept and harmless",
      CollapsedServerSections.decode("everywhere,workspace:rgis,junk") == [
        "everywhere", "workspace:rgis", "junk",
      ])
    let collapsed = CollapsedServerSections.setting(
      .workspace("rgis"), expanded: false, in: "")
    check("collapsing stores the key", collapsed == "workspace:rgis")
    check(
      "expanding removes it",
      CollapsedServerSections.setting(.workspace("rgis"), expanded: true, in: collapsed) == "")
    check(
      "the Servers section never collapses",
      CollapsedServerSections.setting(.servers, expanded: false, in: "everywhere")
        == "everywhere")
    check(
      "stored sorted",
      CollapsedServerSections.encode(["workspace:rgis", "everywhere"])
        == "everywhere,workspace:rgis")
    check("keys", ServerSectionKind.everywhere.collapseKey == "everywhere")
  }

  static func sidebarSelection() {
    print("\nSidebar: selection")
    let sections = WorkspaceSidebar.sections(
      servers: ["ovh", "shopify"], profiles: [("rgis/ovh", "ovh"), ("prod/shopify", "shopify")],
      workspaces: [Workspace(name: "rgis", folders: [], profiles: ["rgis/ovh"])])
    check(
      "aServerOnlyInAWorkspaceMapsToItsFirstRow",
      WorkspaceSidebar.rowPane(for: .server("ovh"), in: sections)
        == .scopedServer(workspace: "rgis", server: "ovh"))
    check(
      "a server in Everywhere maps to itself",
      WorkspaceSidebar.rowPane(for: .server("shopify"), in: sections) == .server("shopify"))
    check(
      "a scoped row whose workspace no longer holds it maps to the server's row",
      WorkspaceSidebar.rowPane(
        for: .scopedServer(workspace: "gone", server: "shopify"), in: sections)
        == .server("shopify"))
    check(
      "a live scoped row is itself",
      WorkspaceSidebar.rowPane(
        for: .scopedServer(workspace: "rgis", server: "ovh"), in: sections)
        == .scopedServer(workspace: "rgis", server: "ovh"))
    for pane: MainPane in [.running, .workspace("rgis"), .server("unknown")] {
      check(
        "\(pane.rawValue) is left alone", WorkspaceSidebar.rowPane(for: pane, in: sections) == pane)
    }
  }

  /// The profile editor's Scope menu: one place, whatever it was in before.
  static func workspaceScoping() {
    print("\nSidebar: a profile's scope")
    var both = sidebarWorkspaces
    both[1].profiles.append("rgis/ovh")
    func holders(_ workspaces: [Workspace]) -> [String] {
      workspaces.filter { $0.profiles.contains("rgis/ovh") }.map(\.name).sorted()
    }
    check(
      "scoping to a workspace leaves it only there",
      holders(WorkspaceScope.scoping("rgis/ovh", to: "empty", in: both)) == ["empty"])
    check(
      "scoping to one it is already in drops the others",
      holders(WorkspaceScope.scoping("rgis/ovh", to: "rgis", in: both)) == ["rgis"])
    check(
      "scoping to Everywhere takes it out of all of them",
      holders(WorkspaceScope.scoping("rgis/ovh", to: nil, in: both)) == [])
    check(
      "scoping to a workspace that does not exist changes nothing",
      WorkspaceScope.scoping("rgis/ovh", to: "nope", in: both) == both)
    check(
      "a scope it already has alone changes nothing",
      WorkspaceScope.scoping("rgis/ovh", to: "rgis", in: sidebarWorkspaces)
        == sidebarWorkspaces)
  }

  static func sidebarDropTargeting() {
    print("\nSidebar: which section a drag lights")
    var targeting = ServerDropTargeting(source: .everywhere)
    check("nothing is lit before the drag is over a target", targeting.lit == nil)
    targeting.target(.workspace("rgis"), isTargeted: true)
    check("a target lights its section", targeting.lit == .workspace("rgis"))
    targeting.target(.workspace("apps"), isTargeted: true)
    targeting.target(.workspace("rgis"), isTargeted: false)
    check(
      "entering the next before leaving the last lights the next",
      targeting.lit == .workspace("apps"))
    targeting.target(.workspace("apps"), isTargeted: false)
    check("leaving every target lights nothing", targeting.lit == nil)
    targeting.target(.everywhere, isTargeted: true)
    check("the section the drag came from never lights", targeting.lit == nil)
    targeting.target(.workspace("rgis"), isTargeted: true)
    targeting.target(.workspace("rgis"), isTargeted: true)
    targeting.target(.workspace("rgis"), isTargeted: false)
    check("two rows of one section count separately", targeting.lit == .workspace("rgis"))
  }

  static func workspaceChangeFilter() {
    print("\nWorkspaces: which file changes call for a rescan")
    let repos: Set<String> = ["/w/rgis/api", "/w/rgis/infra"]
    check(
      "a file inside a repository is not relevant",
      !WorkspaceScope.isRelevantChange("/w/rgis/api/src", repositoryKeys: repos))
    check(
      "a repository's own folder is not relevant",
      !WorkspaceScope.isRelevantChange("/w/rgis/api", repositoryKeys: repos))
    check(
      "a repository's parent is relevant",
      WorkspaceScope.isRelevantChange("/w/rgis", repositoryKeys: repos))
    check(
      "a sibling plain folder is relevant",
      WorkspaceScope.isRelevantChange("/w/rgis/new-clone", repositoryKeys: repos))
    check(
      "a prefix that is not a path component is relevant",
      WorkspaceScope.isRelevantChange("/w/rgis/api-v2", repositoryKeys: repos))
    check(
      "a trailing slash is ignored",
      !WorkspaceScope.isRelevantChange("/w/rgis/api/src/", repositoryKeys: repos))
  }

  static func workspaceAssignments() {
    print("\nWorkspaces: assignments")
    let workspaces = [
      Workspace(name: "rgis", folders: ["A"], profiles: ["rgis/ovh", "prod/npm"]),
      Workspace(name: "mgcrea", folders: ["B"], profiles: ["mgcrea/x", "prod/npm", "gone/x"]),
      Workspace(name: "empty", folders: ["C"], profiles: []),
    ]
    let resolve: (Workspace) -> Set<String> = { workspace in
      Set(
        workspace.folders.flatMap { folder -> [String] in
          switch folder {
          case "A": ["/r/api", "/r/infra"]
          case "B": ["/m/site", "/r/api"]
          default: ["/c"]
          }
        })
    }
    let existing: Set<String> = ["rgis/ovh", "prod/npm", "mgcrea/x", "home/unifi"]
    let map = WorkspaceScope.assignments(
      workspaces: workspaces, existing: existing, resolve: resolve)

    check(
      "a key only in one workspace gets that workspace's profiles",
      map["/r/infra"] == ["rgis/ovh", "prod/npm"])
    check(
      "a key in two workspaces gets the union",
      map["/r/api"] == ["rgis/ovh", "prod/npm", "mgcrea/x"])
    check(
      "a profile id that no longer exists is ignored",
      map.values.allSatisfy { !$0.contains("gone/x") })
    check("a workspace with no live profiles writes no key", map["/c"] == nil)
    check(
      "scoped ids are every id listed, live or not",
      WorkspaceScope.scopedIDs(workspaces) == ["rgis/ovh", "prod/npm", "mgcrea/x", "gone/x"])
  }

  static func workspaceProfileRename() {
    print("\nWorkspaces: a renamed profile")
    let workspaces = [
      Workspace(name: "rgis", folders: ["A"], profiles: ["prod/npm", "rgis/ovh"]),
      // Already holds the new id: a dead profile's id kept by design.
      Workspace(name: "both", folders: ["B"], profiles: ["live/ovh", "rgis/ovh"]),
      Workspace(name: "other", folders: ["C"], profiles: ["prod/npm"]),
    ]
    let out = WorkspaceScope.renamingProfile(workspaces, from: "rgis/ovh", to: "live/ovh")
    check("the id is swapped", out[0].profiles == ["live/ovh", "prod/npm"])
    check("a workspace already holding the new id keeps one", out[1].profiles == ["live/ovh"])
    check("a workspace without the old id is untouched", out[2] == workspaces[2])
    check("nothing else about a workspace moves", out[0].folders == ["A"] && out[0].name == "rgis")
  }

  static func workspaceAlsoGlobal() {
    print("\nWorkspaces: also global in some clients")
    let workspaces = [
      Workspace(
        name: "rgis", folders: ["A"], profiles: ["rgis/grafana", "rgis/ovh"],
        globalIn: ["rgis/grafana": ["claude-desktop"]]),
      Workspace(
        name: "apps", folders: ["B"], profiles: ["rgis/ovh", "local/calque"],
        globalIn: ["rgis/ovh": ["claude-code@skitrust"]]),
    ]
    check(
      "a client on a profile's list gets it globally",
      WorkspaceScope.excludedFromGlobal(workspaces, client: "claude-desktop")
        == ["rgis/ovh", "local/calque"])
    check(
      "every other client still leaves it out",
      WorkspaceScope.excludedFromGlobal(workspaces, client: "cursor")
        == WorkspaceScope.scopedIDs(workspaces))
    check(
      "a profile in two workspaces is global where either says so",
      WorkspaceScope.alsoGlobalIDs(workspaces, client: "claude-code@skitrust") == ["rgis/ovh"])
    check(
      "a Claude Code config directory is its own client",
      WorkspaceScope.alsoGlobalIDs(workspaces, client: "claude-code").isEmpty)

    let stray = Workspace(
      name: "x", folders: [], profiles: ["a/b"],
      globalIn: ["a/b": ["cursor", "claude-desktop", "cursor"], "gone/c": ["cursor"], "a/d": []])
    check(
      "pruning keeps members only, sorted, without repeats",
      stray.pruned().globalIn == ["a/b": ["claude-desktop", "cursor"]])
    check(
      "a profile not in the workspace is global nowhere through it",
      stray.clients(alsoGlobal: "gone/c").isEmpty)

    let moved = WorkspaceScope.moving(["rgis/grafana"], from: "rgis", to: "apps", in: workspaces)
    check("a profile moved out loses its clients", moved[0].globalIn.isEmpty)
    check(
      "and does not take them to the workspace it lands in",
      moved[1].globalIn == ["rgis/ovh": ["claude-code@skitrust"]])
    let everywhere = WorkspaceScope.scoping("rgis/ovh", to: nil, in: workspaces)
    check(
      "a profile sent to Everywhere drops every list",
      everywhere.allSatisfy { $0.globalIn["rgis/ovh"] == nil })
    let renamed = WorkspaceScope.renamingProfile(
      workspaces, from: "rgis/grafana", to: "live/grafana")
    check(
      "a renamed profile keeps its clients",
      renamed[0].globalIn == ["live/grafana": ["claude-desktop"]])
    check(
      "a move that changes nothing compares equal",
      WorkspaceScope.moving(["rgis/grafana"], from: "rgis", to: "rgis", in: workspaces)
        == workspaces)

    let plain = Workspace(name: "p", folders: [], profiles: [])
    let text = (try? JSONEncoder().encode(plain)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    check("an empty map stays out of the file", !text.contains("globalIn"))
    let old = Data(#"{"name":"p","folders":[],"profiles":["a/b"]}"#.utf8)
    check(
      "a file written before it existed decodes with none",
      (try? JSONDecoder().decode(Workspace.self, from: old))?.globalIn == [:])
    let round = (try? JSONEncoder().encode(workspaces[0]))
      .flatMap { try? JSONDecoder().decode(Workspace.self, from: $0) }
    check("a map round-trips", round == workspaces[0])
  }

  /// A renamed profile changes its endpoint, so the merge cannot recognise the
  /// old entry as the one it is replacing. `ProfileStore.rename` names it.
  static func renamedProfileLeavesOneEntry() {
    print("\nRenamed profiles")
    let before: [String: Any] = [
      "mcpServers": [
        "prod-shopify": ["type": "http", "url": "http://127.0.0.1:8720/s/prod/shopify"]
      ]
    ]
    let entries = ["live-shopify": entry(httpReach("shopify", profile: "live"))]

    let untold = ClientWiringMerge.merged(into: before, rootKey: "mcpServers", entries: entries)
    check(
      "without being told, the old entry survives beside the new one",
      (untold["mcpServers"] as? [String: Any])?.count == 2)

    let out = ClientWiringMerge.merged(
      into: before, rootKey: "mcpServers", entries: entries, retiring: ["prod/shopify"])
    let after = out["mcpServers"] as? [String: Any] ?? [:]
    check("retiring the old id leaves exactly one entry", after.count == 1)
    check("and it is the new one", after["live-shopify"] != nil)
  }

  // MARK: - Workspaces: project blocks

  static func projectReconcile() {
    print("\nWorkspaces: reconciling project blocks")
    let ovh = entry(httpReach("ovh", profile: "rgis"))
    let npm = entry(httpReach("npm", profile: "prod"))
    let foreign: [String: Any] = ["command": "npx", "args": ["some-server"]]
    let root: [String: Any] = [
      "numStartups": 12,
      "mcpServers": ["rgis-ovh": ovh],
      "projects": [
        "/r/api": [
          "allowedTools": ["Bash"],
          "mcpServers": ["theirs": foreign, "prod-npm": npm],
        ],
        "/r/old": ["mcpServers": ["rgis-ovh": ovh]],
        "/untouched": ["hasTrustDialogAccepted": true, "mcpServers": ["x": foreign]],
      ],
    ]

    let after = ClientWiringMerge.reconciledProjects(
      root, desired: ["/r/api": ["rgis-ovh": ovh], "/r/new": ["rgis-ovh": ovh]])
    let projects = after["projects"] as? [String: Any] ?? [:]
    func servers(_ folder: String) -> [String: Any]? {
      (projects[folder] as? [String: Any])?["mcpServers"] as? [String: Any]
    }

    check("a desired entry is written", servers("/r/api")?["rgis-ovh"] != nil)
    check(
      "an entry of ours no longer desired there is removed", servers("/r/api")?["prod-npm"] == nil)
    check(
      "a foreign entry in a touched block survives",
      deepEqual(servers("/r/api")?["theirs"], foreign))
    check(
      "other fields of a touched block survive",
      deepEqual((projects["/r/api"] as? [String: Any])?["allowedTools"], ["Bash"]))
    check(
      "a block holding only stale entries of ours is emptied, not deleted",
      servers("/r/old").map { $0.isEmpty } == true)
    check(
      "a new folder gets a bare mcpServers block",
      (projects["/r/new"] as? [String: Any]).map { Array($0.keys) } == ["mcpServers"])
    check(
      "a block with nothing of ours is byte-identical",
      deepEqual(projects["/untouched"], (root["projects"] as? [String: Any])?["/untouched"]))
    check(
      "the global block is not this function's business",
      deepEqual(after["mcpServers"], root["mcpServers"]))
    check("top-level keys survive", deepEqual(after["numStartups"], 12))

    let stripped = ClientWiringMerge.reconciledProjects(after, desired: [:])
    check(
      "an empty desired set removes every entry of ours",
      !ClientWiringMerge.hasOurProjectEntries(stripped))
    check(
      "and leaves foreign ones",
      ((stripped["projects"] as? [String: Any])?["/r/api"] as? [String: Any])
        .flatMap { $0["mcpServers"] as? [String: Any] }?["theirs"] != nil)

    let bare: [String: Any] = ["mcpServers": [String: Any]()]
    check(
      "a config with no projects and nothing desired gains no projects key",
      ClientWiringMerge.reconciledProjects(bare, desired: [:])["projects"] == nil)

    check(
      "hasOurProjectEntries sees an entry of ours", ClientWiringMerge.hasOurProjectEntries(root))
    check(
      "and not a foreign one",
      !ClientWiringMerge.hasOurProjectEntries(["projects": ["/x": ["mcpServers": ["x": foreign]]]]))

    // The global block's rule, d4e003c: over an entry already ours, only what
    // Bastion owns is replaced, so a server the user switched off in their
    // client stays off across an unattended rewire.
    var tuned = ovh
    tuned["disabled"] = true
    tuned["timeout"] = 30
    let rewired = ClientWiringMerge.reconciledProjects(
      ["projects": ["/r/api": ["mcpServers": ["rgis-ovh": tuned]]]],
      desired: ["/r/api": ["rgis-ovh": ovh]])
    let kept =
      ((rewired["projects"] as? [String: Any])?["/r/api"] as? [String: Any])
      .flatMap { $0["mcpServers"] as? [String: Any] }?["rgis-ovh"] as? [String: Any]
    check(
      "a rewire keeps the user's own keys on an entry of ours",
      kept?["disabled"] as? Bool == true && kept?["timeout"] as? Int == 30)
    check("and still writes what Bastion owns", deepEqual(kept?["url"], ovh["url"]))

    // Two scoped profiles reducing to one key in one folder. The global block
    // refuses that; the project block kept whichever a dictionary iterated
    // first, which changes from one launch to the next.
    check(
      "a key two profiles reduce to is named, per folder",
      ClientWiringMerge.ambiguousKeys(["/r/api": ["a-b-c", "x", "a-b-c"], "/r/web": ["a-b-c"]])
        == ["/r/api: a-b-c"])
    check(
      "and none when every key is distinct",
      ClientWiringMerge.ambiguousKeys(["/r/api": ["a", "b"]]).isEmpty)

    let taken = ClientWiringMerge.projectCollisions(
      in: root, keys: ["/r/api": ["theirs", "rgis-ovh"], "/nowhere": ["theirs"]])
    check(
      "a foreign key under a desired key is a collision, named with its folder",
      taken == ["/r/api: theirs"])
  }

  // MARK: - settings.json splice

  /// Shaped like a hand-written Claude Code settings.json: nested objects, an
  /// array, escaped quotes, braces inside strings, non-ASCII, and a trailing
  /// newline.
  static let settingsFixture = """
    {
      "env": { "FOO": "a } b { \\" c", "URL": "https://x.y/z" },
      "permissions": {
        "allow": ["Bash(git status)", "Read(//tmp/**)"]
      },
      "model": "opus",
      "statusLine": {"type": "command", "command": "echo é ✓"}
    }

    """

  static let lockdownEdits: [ClientSettingsSplice.Edit] = [
    ("disableClaudeAiConnectors", true),
    ("allowedMcpServers", [["serverUrl": "http://127.0.0.1:8720/s/*"]]),
  ]

  static func spliced(_ text: String, _ edits: [ClientSettingsSplice.Edit]) -> String? {
    guard let out = try? ClientSettingsSplice.applying(edits, to: Data(text.utf8)) else {
      return nil
    }
    return String(decoding: out, as: UTF8.self)
  }

  static func spliceLeavesEveryOtherByteAlone() {
    print("\nsettings.json: every other byte survives")
    guard let out = spliced(settingsFixture, lockdownEdits) else {
      return check("the fixture splices", false)
    }
    let anchor = settingsFixture.range(of: "\"echo é ✓\"}")!.upperBound
    let head = String(settingsFixture[..<anchor])
    check("everything up to the last value is unchanged", out.hasPrefix(head))
    check("the closing brace and newline are unchanged", out.hasSuffix("\n}\n"))
    check(
      "the members are appended in order, in the file's indentation",
      out.contains(
        "\"echo é ✓\"},\n  \"disableClaudeAiConnectors\": true,\n  \"allowedMcpServers\": [\n"
          + "    {\n      \"serverUrl\": \"http://127.0.0.1:8720/s/*\"\n    }\n  ]\n}"))
    let before = try? ClientSettingsSplice.parse(Data(settingsFixture.utf8)).values
    let after = try? ClientSettingsSplice.parse(Data(out.utf8)).values
    check("the result parses", after != nil)
    for key in ["env", "permissions", "model", "statusLine"] {
      check("'\(key)' is deep-equal after", deepEqual(before?[key], after?[key]))
    }
    check("the new key reads back", deepEqual(after?["disableClaudeAiConnectors"], true))
  }

  static func spliceRoundTrips() {
    print("\nsettings.json: on then off is the original file")
    let on = spliced(settingsFixture, lockdownEdits)
    let offInOrder = on.flatMap {
      spliced($0, [("disableClaudeAiConnectors", nil), ("allowedMcpServers", nil)])
    }
    let offReversed = on.flatMap {
      spliced($0, [("allowedMcpServers", nil), ("disableClaudeAiConnectors", nil)])
    }
    check("removing in write order restores every byte", offInOrder == settingsFixture)
    check("removing in reverse order restores every byte", offReversed == settingsFixture)
    check(
      "applying the same edits twice is idempotent", on.flatMap { spliced($0, lockdownEdits) } == on
    )
    check(
      "removing an absent key changes nothing",
      spliced(settingsFixture, [("nope", nil)]) == settingsFixture)
  }

  static func spliceReplacesOnlyTheValue() {
    print("\nsettings.json: replacing a value touches only its span")
    let out = spliced(settingsFixture, [("model", "sonnet")])
    check(
      "only the value moved",
      out == settingsFixture.replacingOccurrences(of: "\"opus\"", with: "\"sonnet\""))
  }

  static func spliceIntoEmptyShapes() {
    print("\nsettings.json: empty file, empty object, one line")
    check(
      "an empty file becomes an object holding the key",
      spliced("", [("disableClaudeAiConnectors", true)])
        == "{\n  \"disableClaudeAiConnectors\": true\n}\n")
    check(
      "a whitespace-only file does too",
      spliced("  \n", [("disableClaudeAiConnectors", true)])
        == "{\n  \"disableClaudeAiConnectors\": true\n}\n")
    let filled = spliced("{}", lockdownEdits)
    check("{} gains both keys", filled?.contains("\"allowedMcpServers\"") == true)
    check(
      "and loses them again to exactly {}",
      filled.flatMap {
        spliced($0, [("disableClaudeAiConnectors", nil), ("allowedMcpServers", nil)])
      } == "{}")
    check(
      "a one-line object stays on one line",
      spliced("{\"a\":1}", [("disableClaudeAiConnectors", true)])
        == "{\"a\":1, \"disableClaudeAiConnectors\": true}")
    check(
      "a one-line round trip is exact",
      spliced("{\"a\":1}", lockdownEdits).flatMap {
        spliced($0, [("disableClaudeAiConnectors", nil), ("allowedMcpServers", nil)])
      } == "{\"a\":1}")
    func roundTrip(_ text: String) -> String? {
      spliced(text, lockdownEdits).flatMap {
        spliced($0, [("disableClaudeAiConnectors", nil), ("allowedMcpServers", nil)])
      }
    }
    check(
      "an empty object over two lines comes back as {} and a newline", roundTrip("{\n}\n") == "{}\n"
    )
    check("an empty object with a space comes back as {}", roundTrip("{ }") == "{}")
    check("an empty file comes back as {} and a newline", roundTrip("") == "{}\n")
    check("a newline-only file comes back as {} and a newline", roundTrip("\n") == "{}\n")
    check(
      "a non-empty object stays byte-identical",
      roundTrip("{\n  \"model\": \"opus\"\n}\n") == "{\n  \"model\": \"opus\"\n}\n")
  }

  static func spliceKeepsCRLF() {
    print("\nsettings.json: CRLF files stay CRLF")
    let crlf = "{\r\n  \"model\": \"opus\"\r\n}\r\n"
    let on = spliced(crlf, lockdownEdits)
    check(
      "inserted lines end in CRLF",
      on?.contains("\"opus\",\r\n  \"disableClaudeAiConnectors\"") == true)
    check(
      "no bare LF is introduced",
      on?.replacingOccurrences(of: "\r\n", with: "").contains("\n") == false)
    check(
      "on then off is the original",
      on.flatMap { spliced($0, [("disableClaudeAiConnectors", nil), ("allowedMcpServers", nil)]) }
        == crlf)
  }

  static func spliceRefusesWhatItCannotRoundTrip() {
    print("\nsettings.json: refusals")
    func refusal(_ text: String) -> ClientSettingsSplice.ParseError? {
      do {
        _ = try ClientSettingsSplice.parse(Data(text.utf8))
        return nil
      } catch let error as ClientSettingsSplice.ParseError {
        return error
      } catch {
        return nil
      }
    }
    check("a line comment", refusal("{\n  // hi\n  \"a\": 1\n}") == .comment(offset: 4))
    check(
      "a block comment inside a value",
      { if case .comment = refusal("{\"a\": [1, /* x */ 2]}") { true } else { false } }())
    check("a top-level trailing comma", refusal("{\"a\": 1,\n}") == .trailingComma(offset: 7))
    check("a nested trailing comma", refusal("{\"a\": [1, 2,]}") != nil)
    check("a key set twice", refusal("{\"a\": 1, \"a\": 2}") == .duplicateKey("a"))
    check("a top-level array", refusal("[1]") == .notAnObject)
    check("a byte-order mark", refusal("\u{FEFF}{}") == .notAnObject)
    check("an unterminated string", refusal("{\"a\": \"x}") != nil)
    check("bytes after the object", refusal("{} {}") != nil)
    let notUTF8: ClientSettingsSplice.ParseError? = {
      do {
        _ = try ClientSettingsSplice.parse(Data([0x7B, 0xFF, 0x7D]))
        return nil
      } catch { return error as? ClientSettingsSplice.ParseError }
    }()
    check("invalid UTF-8", notUTF8 == .notUTF8)
  }

  static func spliceRewriteOnDisk() {
    print("\nsettings.json: rewrite on disk")
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("splice-\(UUID().uuidString)")
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let edits: ([String: Any]) -> [ClientSettingsSplice.Edit] = { _ in lockdownEdits }

    // A refusal never writes, and leaves no backup.
    let commented = dir.appendingPathComponent("commented.json")
    try? Data("{ // x\n}".utf8).write(to: commented)
    var refused = false
    do {
      try ClientSettingsSplice.rewrite(commented, backupSuffix: "bastion-backup", edits: edits)
    } catch is ClientSettingsSplice.ParseError {
      refused = true
    } catch {}
    check("a file with a comment is refused", refused)
    check("and left byte-identical", (try? Data(contentsOf: commented)) == Data("{ // x\n}".utf8))
    check("with no backup", !fm.fileExists(atPath: commented.path + ".bastion-backup"))

    // A missing file is created, with no backup to report.
    let fresh = dir.appendingPathComponent("fresh/settings.json")
    let freshBackup = try? ClientSettingsSplice.rewrite(
      fresh, backupSuffix: "bastion-backup", edits: edits)
    check("a missing file is created", fm.fileExists(atPath: fresh.path))
    check("with no backup", freshBackup == nil)

    // An existing file is backed up once; an identical second pass writes nothing.
    let existing = dir.appendingPathComponent("settings.json")
    try? Data(settingsFixture.utf8).write(to: existing)
    let first = try? ClientSettingsSplice.rewrite(
      existing, backupSuffix: "bastion-backup", edits: edits)
    check("the first write leaves a backup", first != nil)
    check(
      "holding the original",
      first.flatMap { try? Data(contentsOf: $0) } == Data(settingsFixture.utf8))
    try? fm.removeItem(at: first ?? existing.appendingPathExtension("bastion-backup"))
    let second = try? ClientSettingsSplice.rewrite(
      existing, backupSuffix: "bastion-backup", edits: edits)
    check("an identical second pass writes nothing", second == nil)
    check("and makes no new backup", !fm.fileExists(atPath: existing.path + ".bastion-backup"))
    let litter =
      (try? fm.contentsOfDirectory(atPath: dir.path))?.filter { $0.hasSuffix(".tmp") } ?? []
    check("no temp files are left behind", litter.isEmpty)

    // A symlinked settings.json is written through; the link stays a link.
    let target = dir.appendingPathComponent("dotfiles-settings.json")
    let link = dir.appendingPathComponent("linked/settings.json")
    try? fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data("{}\n".utf8).write(to: target)
    try? fm.createSymbolicLink(at: link, withDestinationURL: target)
    _ = try? ClientSettingsSplice.rewrite(link, backupSuffix: "bastion-backup", edits: edits)
    let isLink = (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil
    check("the link is still a link", isLink)
    check(
      "and its target was written",
      (try? String(contentsOf: target, encoding: .utf8))?.contains("allowedMcpServers") == true)

    // Claude Code writing between the read and the write: refused, its change kept.
    let racy = dir.appendingPathComponent("racy.json")
    try? Data("{\"a\": 1}".utf8).write(to: racy)
    var raced = false
    do {
      try ClientSettingsSplice.rewrite(racy, backupSuffix: "bastion-backup") { _ in
        try? Data("{\"a\": 1, \"b\": 2}".utf8).write(to: racy)
        return lockdownEdits
      }
    } catch WiringFile.WriteError.changedUnderneath(_) {
      raced = true
    } catch {}
    check("a write over a file that moved is refused", raced)
    check(
      "and the other writer's change survives",
      (try? String(contentsOf: racy, encoding: .utf8)) == "{\"a\": 1, \"b\": 2}")
  }

  // MARK: - Only Bastion

  static let cupertino = "/Applications/Cupertino.app/Contents/Helpers/cupertino-bridge"

  /// A profile's `.claude.json`: Bastion's own entries (global and project), a
  /// stdio bridge, a local HTTP server, an entry with nothing launchable, the
  /// same URL twice, and a project block holding no servers.
  static let lockdownConfig: [String: Any] = [
    "mcpServers": [
      "prod-stripe": entry(httpReach("stripe")),
      "cupertino-mail": [
        "type": "stdio", "command": cupertino,
        "args": ["--server=mail", "--client=claude-code"], "env": [String: Any](),
      ],
      "armada": ["type": "http", "url": "http://127.0.0.1:8790/mcp"],
      "broken": ["type": "stdio"],
    ],
    "projects": [
      "/r/b": [
        "mcpServers": ["armada-again": ["type": "http", "url": "http://127.0.0.1:8790/mcp"]]
      ],
      "/r/a": [
        "mcpServers": [
          "local-db": ["command": "npx", "args": ["-y", "db-mcp"]],
          "prod-npm": entry(httpReach("npm")),
        ]
      ],
      "/r/empty": ["allowedTools": [String]()],
    ],
  ]

  static func lockdownPlanIsBastionPlusTheConfig() {
    print("\nOnly Bastion: the allowlist")
    let plan = ClientLockdown.plan(claudeConfig: lockdownConfig, port: 8720)
    check(
      "Bastion's wildcard first, then global, then projects by path, sorted, deduplicated",
      deepEqual(
        plan.allowed,
        [
          ["serverUrl": "http://127.0.0.1:8720/s/*"],
          ["serverUrl": "http://127.0.0.1:8790/mcp"],
          ["serverCommand": [cupertino, "--server=mail", "--client=claude-code"]],
          ["serverCommand": ["npx", "-y", "db-mcp"]],
        ]))
    check(
      "labels name where each rule came from",
      plan.rules.map(\.label) == ["Bastion", "armada", "cupertino-mail", "local-db"])
    check(
      "every kept key is listed, duplicates included",
      plan.kept == ["armada", "cupertino-mail", "local-db", "armada-again"])
    check("an entry with no url or command is skipped and named", plan.skipped == ["broken"])
    check(
      "Bastion's own entries are never listed one by one",
      !plan.kept.contains("prod-stripe") && !plan.kept.contains("prod-npm"))
    check(
      "an empty config is Bastion alone",
      deepEqual(
        ClientLockdown.plan(claudeConfig: [:], port: 9000).allowed,
        [["serverUrl": "http://127.0.0.1:9000/s/*"]]))
  }

  static func lockdownRecognisesItsOwnPattern() {
    print("\nOnly Bastion: recognising Bastion's entry")
    func ours(_ url: String) -> Bool { ClientLockdown.isBastionPattern(["serverUrl": url]) }
    check("127.0.0.1", ours("http://127.0.0.1:8720/s/*"))
    check("localhost, another port", ours("http://localhost:1/s/*"))
    check("[::1]", ours("http://[::1]:8720/s/*"))
    check("not one endpoint", !ours("http://127.0.0.1:8720/s/prod/x"))
    check("not https", !ours("https://127.0.0.1:8720/s/*"))
    check("not another host", !ours("http://10.0.0.1:8720/s/*"))
    check("not a command entry", !ClientLockdown.isBastionPattern(["serverCommand": ["x"]]))
  }

  static func lockdownStateTable() {
    print("\nOnly Bastion: state")
    let plan = ClientLockdown.plan(claudeConfig: lockdownConfig, port: 8720)
    let on: [String: Any] = ["disableClaudeAiConnectors": true, "allowedMcpServers": plan.allowed]
    func state(_ settings: [String: Any], enabled: Bool = true) -> ClientLockdown.State {
      ClientLockdown.state(settings: settings, plan: plan, enabled: enabled)
    }
    check("nothing, switched off: off", state([:], enabled: false) == .off)
    check(
      "our wildcard, switched off: left behind",
      state(["allowedMcpServers": [["serverUrl": "http://127.0.0.1:9999/s/*"]]], enabled: false)
        == .leftBehind)
    check("exactly the plan: on", state(on) == .on)
    check(
      "the plan in another order: still on",
      state([
        "disableClaudeAiConnectors": true, "allowedMcpServers": Array(plan.allowed.reversed()),
      ]) == .on)
    check(
      "a server missing: stale, named",
      state([
        "disableClaudeAiConnectors": true, "allowedMcpServers": Array(plan.allowed.dropLast()),
      ])
        == .stale(missing: ["local-db"]))
    var moved = plan.allowed
    moved[0] = ["serverUrl": "http://127.0.0.1:9000/s/*"]
    check(
      "the port moved: stale, Bastion named",
      state(["disableClaudeAiConnectors": true, "allowedMcpServers": moved])
        == .stale(missing: ["Bastion"]))
    check(
      "a server since removed: still on, the extra rule is harmless",
      state([
        "disableClaudeAiConnectors": true,
        "allowedMcpServers": plan.allowed + [["serverUrl": "https://gone"]],
      ]) == .on)
    check(
      "a hand entry beside the full plan: on",
      state([
        "disableClaudeAiConnectors": true,
        "allowedMcpServers": plan.allowed + [["serverName": "repo-db"]],
      ]) == .on)
    check(
      "a wildcard on an old port beside a hand entry: stale, Bastion named",
      state([
        "disableClaudeAiConnectors": true,
        "allowedMcpServers": [["serverUrl": "http://127.0.0.1:9000/s/*"]]
          + Array(plan.allowed.dropFirst()) + [["serverName": "repo-db"]],
      ]) == .stale(missing: ["Bastion"]))
    check(
      "connectors set to 1: drifted, not on",
      state(["disableClaudeAiConnectors": 1, "allowedMcpServers": plan.allowed])
        == .drifted(["disableClaudeAiConnectors"]))
    check(
      "connectors switched back on: drifted",
      state(["disableClaudeAiConnectors": false, "allowedMcpServers": plan.allowed])
        == .drifted(["disableClaudeAiConnectors"]))
    check(
      "our wildcard edited out: drifted",
      state(["disableClaudeAiConnectors": true, "allowedMcpServers": [["serverUrl": "http://x"]]])
        == .drifted(["allowedMcpServers"]))
    check(
      "both gone: drifted, both named",
      state([:]) == .drifted(["disableClaudeAiConnectors", "allowedMcpServers"]))
    check(
      "stale reads as a sentence",
      ClientLockdown.State.stale(missing: ["local-db"]).summary
        == "stale — local-db not allowed")
    check("on reads as on", ClientLockdown.State.on.summary == "on")
  }

  static func lockdownRefreshesOnlyWhenStale() {
    print("\nOnly Bastion: what a change to .claude.json may rewrite")
    check(
      "stale: brought current",
      ClientLockdown.refreshesOnChange(.stale(missing: ["cupertino-desktop"])))
    check("on: nothing to write", !ClientLockdown.refreshesOnChange(.on))
    check("off: not Bastion's to write", !ClientLockdown.refreshesOnChange(.off))
    check("left behind: not Bastion's to write", !ClientLockdown.refreshesOnChange(.leftBehind))
    check(
      "drifted: a hand edit is asked about, never overwritten unasked",
      !ClientLockdown.refreshesOnChange(.drifted(["allowedMcpServers"])))
    check(
      "unreadable: nothing the splice could write",
      !ClientLockdown.refreshesOnChange(.unreadable("trailing comma")))
  }

  static func lockdownEnablingAndDisabling() {
    print("\nOnly Bastion: what is written and removed")
    let plan = ClientLockdown.plan(claudeConfig: lockdownConfig, port: 8720)
    func keys(_ edits: [ClientSettingsSplice.Edit]) -> [String] { edits.map(\.key) }
    func canonical(_ value: Any) -> String { ClientLockdown.canonical(value) }
    func enabling(_ current: [String: Any], recorded: Set<String> = [], force: Bool = false)
      -> Result<(edits: [ClientSettingsSplice.Edit], owned: Set<String>), ClientLockdown.Refusal>
    {
      do {
        return .success(
          try ClientLockdown.enabling(
            current: current, plan: plan, recorded: recorded, force: force))
      } catch let refusal as ClientLockdown.Refusal {
        return .failure(refusal)
      } catch { fatalError("\(error)") }
    }

    let fresh = try? enabling([:]).get()
    check(
      "an empty file gets both keys, in order",
      fresh.map { keys($0.edits) } == ["disableClaudeAiConnectors", "allowedMcpServers"])
    check(
      "and Bastion owns both", fresh?.owned == ["disableClaudeAiConnectors", "allowedMcpServers"])

    let handSet = try? enabling(["disableClaudeAiConnectors": true]).get()
    check(
      "a hand-set true is adopted, not rewritten",
      handSet.map { keys($0.edits) } == ["allowedMcpServers"])
    check("and not recorded, so it outlives the switch", handSet?.owned == ["allowedMcpServers"])

    let foreignList: [String: Any] = ["allowedMcpServers": [["serverName": "mine"]]]
    check("a hand-written allowlist is a collision", (try? enabling(foreignList).get()) == nil)
    if case .failure(let refusal) = enabling(foreignList) {
      check("naming the key", refusal == .collision(["allowedMcpServers"]))
    }
    check(
      "force takes it over and records it",
      (try? enabling(foreignList, force: true).get())?.owned.contains("allowedMcpServers") == true)
    check(
      "a hand-set false is a collision",
      (try? enabling(["disableClaudeAiConnectors": false]).get()) == nil)

    let stale: [String: Any] = [
      "disableClaudeAiConnectors": true,
      "allowedMcpServers": [["serverUrl": "http://127.0.0.1:8720/s/*"]],
    ]
    let refreshed = try? enabling(
      stale, recorded: ["disableClaudeAiConnectors", "allowedMcpServers"]
    ).get()
    check(
      "a stale list of ours is rewritten without force",
      refreshed.map { keys($0.edits) } == ["allowedMcpServers"])
    check(
      "keeping the record", refreshed?.owned == ["disableClaudeAiConnectors", "allowedMcpServers"])
    let current: [String: Any] = [
      "disableClaudeAiConnectors": true, "allowedMcpServers": plan.allowed,
    ]
    check("a current file needs no edits", (try? enabling(current).get())?.edits.isEmpty == true)

    let hand: [String: Any] = ["serverName": "repo-db"]
    let besideFull = try? enabling([
      "disableClaudeAiConnectors": true, "allowedMcpServers": plan.allowed + [hand],
    ]).get()
    check("a hand entry beside the full plan needs no edits", besideFull?.edits.isEmpty == true)
    check("and the list is recorded as Bastion's", besideFull?.owned == ["allowedMcpServers"])

    let missingLast: [String: Any] = [
      "disableClaudeAiConnectors": true,
      "allowedMcpServers": Array(plan.allowed.dropLast()) + [hand],
    ]
    let added = try? enabling(missingLast).get()
    check(
      "a hand entry beside a plan missing local-db: the plan, then the entry",
      added?.edits.count == 1 && added?.edits.first?.key == "allowedMcpServers"
        && added?.edits.first?.value.map(canonical) == canonical(plan.allowed + [hand]))

    let oldPort: [String: Any] = [
      "disableClaudeAiConnectors": true,
      "allowedMcpServers": [["serverUrl": "http://127.0.0.1:9000/s/*"], hand]
        + Array(plan.allowed.dropFirst()),
    ]
    check(
      "an old-port wildcard beside a hand entry reads stale before the edit",
      ClientLockdown.state(settings: oldPort, plan: plan, enabled: true)
        == .stale(missing: ["Bastion"]))
    let moved = try? enabling(oldPort).get()
    check(
      "the edit holds the new wildcard, drops the old one, keeps the hand entry",
      moved?.edits.first?.value.map(canonical) == canonical(plan.allowed + [hand]))

    let exact: [String: Any] = ["allowedMcpServers": plan.allowed]
    let adopted = try? enabling(exact).get()
    check(
      "an exact allowlist is recorded though nothing is rewritten",
      adopted?.owned.contains("allowedMcpServers") == true
        && adopted?.edits.map(\.key) == ["disableClaudeAiConnectors"])
    if let adopted,
      let off = try? ClientLockdown.disabling(
        current: ["disableClaudeAiConnectors": true, "allowedMcpServers": plan.allowed],
        recorded: adopted.owned, force: false)
    {
      check(
        "so off removes it", off.map(\.key) == ["disableClaudeAiConnectors", "allowedMcpServers"])
    } else {
      check("so off removes it", false)
    }

    check(
      "connectors set to 1 is a collision, not an adoption",
      {
        if case .failure(let refusal) = enabling(["disableClaudeAiConnectors": 1]) {
          return refusal == .collision(["disableClaudeAiConnectors"])
        }
        return false
      }())

    let both: Set<String> = ["disableClaudeAiConnectors", "allowedMcpServers"]
    check(
      "off removes both recorded keys",
      (try? ClientLockdown.disabling(current: current, recorded: both, force: false)).map(keys) == [
        "disableClaudeAiConnectors", "allowedMcpServers",
      ])
    check(
      "an unrecorded key stays",
      (try? ClientLockdown.disabling(
        current: current, recorded: ["allowedMcpServers"], force: false)).map(keys) == [
          "allowedMcpServers"
        ])
    let edited: [String: Any] = [
      "disableClaudeAiConnectors": false, "allowedMcpServers": plan.allowed,
    ]
    var refused: ClientLockdown.Refusal?
    do { _ = try ClientLockdown.disabling(current: edited, recorded: both, force: false) } catch let
      r as ClientLockdown.Refusal
    { refused = r } catch {}
    check(
      "a recorded key edited by hand refuses off",
      refused == .drifted(["disableClaudeAiConnectors"]))
    check(
      "force removes it anyway",
      (try? ClientLockdown.disabling(current: edited, recorded: both, force: true)).map(keys) == [
        "disableClaudeAiConnectors", "allowedMcpServers",
      ])
    check(
      "a recorded key already gone is skipped",
      (try? ClientLockdown.disabling(current: [:], recorded: both, force: false))?.isEmpty == true)
  }

  static func lockdownRecordRoundTrips() {
    print("\nOnly Bastion: the record")
    let suite = "wiring-check-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else {
      return check("a scratch defaults suite", false)
    }
    defer { defaults.removePersistentDomain(forName: suite) }
    check(
      "nothing recorded reads as switched off",
      ClientLockdown.recorded("claude-code", defaults) == nil)
    ClientLockdown.record("claude-code", owned: [], defaults)
    check(
      "an empty record still reads as switched on",
      ClientLockdown.recorded("claude-code", defaults) == [])
    ClientLockdown.record("claude-code@x", owned: ["allowedMcpServers"], defaults)
    check(
      "each id keeps its own keys",
      ClientLockdown.recorded("claude-code@x", defaults) == ["allowedMcpServers"])
    defaults.set(
      ["claude-code@x": "garbage", "claude-code": ["allowedMcpServers"]],
      forKey: ClientLockdown.defaultsKey)
    check(
      "a malformed record leaves the other ids readable",
      ClientLockdown.recorded("claude-code", defaults) == ["allowedMcpServers"]
        && ClientLockdown.recorded("claude-code@x", defaults) == nil)
    ClientLockdown.record("claude-code-2", owned: [], defaults)
    check(
      "and a later record keeps them",
      ClientLockdown.recorded("claude-code", defaults) == ["allowedMcpServers"]
        && ClientLockdown.recorded("claude-code-2", defaults) == [])
    ClientLockdown.record("claude-code@x", owned: ["allowedMcpServers"], defaults)
    ClientLockdown.forget("claude-code", defaults)
    check(
      "forget removes one id",
      ClientLockdown.recorded("claude-code", defaults) == nil
        && ClientLockdown.recorded("claude-code@x", defaults) != nil)
  }

  static func lockdownSplicesIntoARealShape() {
    print("\nOnly Bastion: through the splice")
    let plan = ClientLockdown.plan(claudeConfig: lockdownConfig, port: 8720)
    let data = Data(settingsFixture.utf8)
    guard let doc = try? ClientSettingsSplice.parse(data),
      let on = try? ClientLockdown.enabling(
        current: doc.values, plan: plan, recorded: [], force: false),
      let written = try? ClientSettingsSplice.applying(on.edits, to: data),
      let after = try? ClientSettingsSplice.parse(written)
    else { return check("enable splices into the fixture", false) }
    check(
      "the result is on",
      ClientLockdown.state(settings: after.values, plan: plan, enabled: true) == .on)
    guard
      let off = try? ClientLockdown.disabling(
        current: after.values, recorded: on.owned, force: false),
      let restored = try? ClientSettingsSplice.applying(off, to: written)
    else { return check("disable splices back out", false) }
    check("on then off is the original file", restored == data)
  }

  // MARK: - Project files: Codex, Grok, agy

  static let tokenFile = "/Users/x/Library/Application Support/io.mgcrea.bastion/client-tokens/c"

  static func grokEntry(_ id: String, profile: String = "prod") -> [String: Any] {
    ["url": "http://127.0.0.1:\(port)/s/\(profile)/\(id)", "bearer_token_file": tokenFile]
  }

  static func bridgeEntry(_ id: String, profile: String = "prod") -> [String: Any] {
    [
      "command": bridge,
      "args": ["--profile=\(profile)", "--server=\(id)", "--token-file=\(tokenFile)"],
    ]
  }

  static func written(_ result: (plan: ProjectFiles.Plan, skipped: [String])) -> String? {
    if case .write(let text) = result.plan { return text }
    return nil
  }

  static func projectFilesTOMLPlan() {
    print("\nProject files: a folder's config.toml")
    let desired = ["prod-shopify": grokEntry("shopify")]
    check(
      "nothing wanted and no file is nothing to do",
      ProjectFiles.planTOML(existing: nil, desired: [:], layout: .grok, owned: true).plan
        == .unchanged)
    guard
      let fresh = written(
        ProjectFiles.planTOML(existing: nil, desired: desired, layout: .grok, owned: true)),
      let document = try? WiringTOML.scan(fresh)
    else { return check("a new file is written", false) }
    check(
      "a new file holds the entry, and no token",
      ClientWiringMerge.isOurs(document.servers["prod-shopify"])
        && fresh.contains("bearer_token_file = \"\(tokenFile)\"")
        && !fresh.contains("Bearer") && !fresh.contains("headers"))
    check(
      "writing it again changes nothing",
      ProjectFiles.planTOML(existing: fresh, desired: desired, layout: .grok, owned: true).plan
        == .unchanged)

    let foreign = "model = \"o3\"\n\n[mcp_servers.mine]\ncommand = \"npx\"\n"
    if case .refused = ProjectFiles.planTOML(
      existing: foreign, desired: desired, layout: .codex, owned: false
    )
    .plan {
      check("a file of the repository's own is refused", true)
    } else {
      check("a file of the repository's own is refused", false)
    }
    check(
      "and left alone when nothing is wanted there",
      ProjectFiles.planTOML(existing: foreign, desired: [:], layout: .codex, owned: false).plan
        == .unchanged)
    if case .refused = ProjectFiles.planTOML(
      existing: fresh, desired: desired, layout: .grok, owned: false
    ).plan {
      check("a file not in the ledger is refused even with entries shaped like Bastion's", true)
    } else {
      check("a file not in the ledger is refused even with entries shaped like Bastion's", false)
    }
    check(
      "and never emptied",
      ProjectFiles.planTOML(existing: fresh, desired: [:], layout: .grok, owned: false).plan
        == .unchanged)

    let shared = foreign + "\n" + fresh
    let emptied = written(
      ProjectFiles.planTOML(existing: shared, desired: [:], layout: .codex, owned: true))
    check(
      "emptying a shared file keeps every other line",
      emptied.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        == foreign.trimmingCharacters(in: .whitespacesAndNewlines))
    check(
      "emptying a file of Bastion's alone deletes it",
      ProjectFiles.planTOML(existing: fresh, desired: [:], layout: .grok, owned: true).plan
        == .delete)

    let disabled = fresh + "enabled = false\n"
    let rewritten = written(
      ProjectFiles.planTOML(
        existing: disabled, desired: ["prod-shopify": grokEntry("shopify", profile: "other")],
        layout: .grok, owned: true))
    check(
      "a rewrite keeps the user's enabled = false",
      rewritten.flatMap { try? WiringTOML.scan($0) }?.tables["prod-shopify"]?.isDisabled == true)

    let taken = ProjectFiles.planTOML(
      existing: shared,
      desired: ["mine": grokEntry("keycloak"), "prod-shopify": grokEntry("shopify")],
      layout: .codex, owned: true)
    check("a key somebody else holds is skipped", taken.skipped == ["mine"])
    check(
      "and their entry is untouched",
      written(taken).map { $0.contains("[mcp_servers.mine]\ncommand = \"npx\"") }
        ?? (taken.plan == .unchanged))
  }

  static func projectFilesPluginPlan() {
    print("\nProject files: agy's plugin")
    let desired = ["prod-shopify": bridgeEntry("shopify")]
    guard
      let fresh = written(
        ProjectFiles.planPlugin(existing: nil, manifest: nil, desired: desired, owned: true)),
      let root = try? JSONSerialization.jsonObject(with: Data(fresh.utf8)) as? [String: Any],
      let servers = root["mcpServers"] as? [String: Any]
    else { return check("a new plugin config is written", false) }
    check(
      "it holds the bridge entry with a token file and no token",
      ClientWiringMerge.isOurs(servers["prod-shopify"]) && !fresh.contains("BASTION_TOKEN")
        && fresh.contains("--token-file="))
    let manifest = ProjectFiles.json(ProjectFiles.pluginManifest)
    check(
      "writing it again changes nothing",
      ProjectFiles.planPlugin(existing: fresh, manifest: manifest, desired: desired, owned: true)
        .plan
        == .unchanged)
    check(
      "emptying it deletes it",
      ProjectFiles.planPlugin(existing: fresh, manifest: manifest, desired: [:], owned: true).plan
        == .delete)
    let other = "{\"name\": \"team-kit\"}"
    if case .refused = ProjectFiles.planPlugin(
      existing: fresh, manifest: other, desired: desired, owned: true
    )
    .plan {
      check("another plugin in the folder is refused", true)
    } else {
      check("another plugin in the folder is refused", false)
    }
    if case .refused = ProjectFiles.planPlugin(
      existing: fresh, manifest: nil, desired: desired, owned: true
    )
    .plan {
      check("a config with no manifest is refused", true)
    } else {
      check("a config with no manifest is refused", false)
    }
    let mixed = ProjectFiles.json([
      "mcpServers": [
        "prod-shopify": bridgeEntry("shopify").merging(["disabled": true]) { a, _ in a },
        "mine": ["command": "npx"],
      ]
    ])
    let kept =
      written(
        ProjectFiles.planPlugin(
          existing: mixed, manifest: manifest,
          desired: ["prod-shopify": bridgeEntry("shopify", profile: "x")], owned: true)
      )
      .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?[
        "mcpServers"] as? [String: Any]
    check(
      "a rewrite keeps the user's disabled and their own server",
      (kept?["prod-shopify"] as? [String: Any])?["disabled"] as? Bool == true
        && kept?["mine"] != nil)
  }

  static func projectFilesOnDisk() {
    print("\nProject files: on disk")
    let root = (NSTemporaryDirectory() as NSString).appendingPathComponent(
      "bastion-project-files-\(UUID().uuidString)")
    let manager = FileManager.default
    defer { try? manager.removeItem(atPath: root) }
    func folder(_ name: String) -> String {
      let path = (root as NSString).appendingPathComponent(name)
      try? manager.createDirectory(atPath: path, withIntermediateDirectories: true)
      return path
    }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    let fresh = folder("fresh")
    let theirs = folder("theirs")
    let theirsText = "[mcp_servers.mine]\ncommand = \"npx\"\n"
    try? manager.createDirectory(
      atPath: theirs + "/.codex", withIntermediateDirectories: true)
    try? theirsText.write(toFile: theirs + "/.codex/config.toml", atomically: true, encoding: .utf8)
    let gone = (root as NSString).appendingPathComponent("gone")

    let desired = ["prod-shopify": bridgeEntry("shopify")]
    var outcome = ProjectFiles.reconcile(
      layout: .codex, desired: [fresh: desired, theirs: desired], previous: [gone])
    check("a new folder gets the file", read(fresh + "/.codex/config.toml") != nil)
    check("the ledger names it and not the refused folder", outcome.holding == [fresh, gone])
    check(
      "the repository's own file is untouched", read(theirs + "/.codex/config.toml") == theirsText)
    check("and named as refused", outcome.refused[theirs] != nil)
    check("a folder that is gone is not created", !manager.fileExists(atPath: gone))

    // A teammate committed a file Bastion wrote: shaped like Bastion's, and
    // still not Bastion's to edit, now or on the next pass.
    let committed = folder("committed")
    try? manager.createDirectory(
      atPath: committed + "/.codex", withIntermediateDirectories: true)
    let committedText = read(fresh + "/.codex/config.toml") ?? ""
    try? committedText.write(
      toFile: committed + "/.codex/config.toml", atomically: true, encoding: .utf8)
    let adopted = ProjectFiles.reconcile(
      layout: .codex, desired: [committed: ["prod-npm": bridgeEntry("npm")]], previous: [])
    check(
      "a file not in the ledger is not taken into it for holding Bastion's entries",
      !adopted.holding.contains(committed) && adopted.refused[committed] != nil)
    _ = ProjectFiles.reconcile(layout: .codex, desired: [:], previous: adopted.holding)
    check(
      "so the next pass leaves it alone",
      read(committed + "/.codex/config.toml") == committedText)

    try? "keep".write(toFile: fresh + "/.codex/notes", atomically: true, encoding: .utf8)
    outcome = ProjectFiles.reconcile(layout: .codex, desired: [:], previous: [fresh])
    check(
      "taking the folder out removes the file",
      !manager.fileExists(atPath: fresh + "/.codex/config.toml") && outcome.holding.isEmpty)
    check(
      "but not a folder with somebody else's file in it", read(fresh + "/.codex/notes") == "keep")
    try? manager.removeItem(atPath: fresh + "/.codex/notes")
    _ = ProjectFiles.reconcile(layout: .codex, desired: [fresh: desired], previous: [])
    _ = ProjectFiles.reconcile(layout: .codex, desired: [:], previous: [fresh])
    check("an emptied .codex folder goes too", !manager.fileExists(atPath: fresh + "/.codex"))

    let agy = folder("agy")
    try? manager.createDirectory(atPath: agy + "/.agents/skills", withIntermediateDirectories: true)
    outcome = ProjectFiles.reconcile(
      layout: .antigravity, desired: [agy: desired], previous: [])
    check(
      "agy gets a plugin with a manifest",
      read(agy + "/.agents/plugins/bastion/plugin.json")?.contains("\"name\" : \"bastion\"") == true
        && read(agy + "/.agents/plugins/bastion/mcp_config.json") != nil
        && outcome.holding == [agy])
    _ = ProjectFiles.reconcile(layout: .antigravity, desired: [:], previous: [agy])
    check(
      "emptying it removes the plugin folder and keeps .agents/skills",
      !manager.fileExists(atPath: agy + "/.agents/plugins")
        && manager.fileExists(atPath: agy + "/.agents/skills"))

    let home = folder("home")
    outcome = ProjectFiles.reconcile(
      layout: .antigravity, desired: [home: desired], previous: [], home: home)
    check(
      "the home folder is refused",
      outcome.refused[home] != nil && !manager.fileExists(atPath: home + "/.agents"))
    let global = folder("home/.codex")
    let globalText = "[mcp_servers.prod-shopify]\nurl = \"http://127.0.0.1:8720/s/prod/shopify\"\n"
    try? globalText.write(toFile: global + "/config.toml", atomically: true, encoding: .utf8)
    let linked = folder("linked")
    try? manager.createSymbolicLink(atPath: linked + "/.codex", withDestinationPath: global)
    outcome = ProjectFiles.reconcile(
      layout: .codex, desired: [:], previous: [linked], protected: [global + "/config.toml"])
    check(
      "a .codex linked to the global one is refused, and the global file untouched",
      outcome.refused[linked] != nil && read(global + "/config.toml") == globalText)
    let away = (root as NSString).appendingPathComponent("unmounted")
    outcome = ProjectFiles.reconcile(layout: .codex, desired: [:], previous: [away])
    check("a folder that is not there stays in the ledger", outcome.holding == [away])
    let broken = folder("broken")
    try? manager.createDirectory(atPath: broken + "/.codex", withIntermediateDirectories: true)
    try? "[mcp_servers.x\n".write(
      toFile: broken + "/.codex/config.toml", atomically: true, encoding: .utf8)
    outcome = ProjectFiles.reconcile(layout: .codex, desired: [:], previous: [broken])
    check(
      "so does one whose file cannot be read, which is left as it is",
      outcome.holding == [broken] && read(broken + "/.codex/config.toml") == "[mcp_servers.x\n")
  }

  static func projectFilesWorktreesAndExcludes() {
    print("\nProject files: worktrees and excludes")
    let fs = tree(
      [
        "/r/.git/worktrees/one", "/r/.git/worktrees/two", "/r/.git/worktrees/three", "/wt/one",
        "/p",
      ],
      files: [
        "/r/.git/worktrees/one/gitdir": "/wt/one/.git\n",
        "/r/.git/worktrees/one/commondir": "../..\n",
        "/r/.git/worktrees/two/gitdir": "/wt/missing/.git\n",
        "/r/.git/worktrees/three/gitdir": "relative/.git\n",
        "/wt/one/.git": "gitdir: /r/.git/worktrees/one\n",
      ])
    check(
      "a worktree whose folder exists is found",
      ProjectFiles.worktrees(of: "/r", fs: fs) == ["/wt/one"])
    check("none for a folder outside git", ProjectFiles.worktrees(of: "/p", fs: fs).isEmpty)
    let excludes = ProjectFiles.excludes(
      [.codex: ["/r"], .grok: ["/wt/one"], .antigravity: ["/p"]], fs: fs)
    check(
      "a worktree's lines go to its repository's exclude",
      excludes == ["/r/.git/info/exclude": ["/.codex/config.toml", "/.grok/config.toml"]])
    let both = GitExcludeBlock.mcp.updated(
      GitExcludeBlock.skills.updated("*.log\n", entries: ["/.agents/skills/a"]),
      entries: ["/.codex/config.toml"])
    check(
      "the MCP block sits beside the skills block",
      both.contains(GitExcludeBlock.skills.begin) && both.contains(GitExcludeBlock.mcp.begin))
    check(
      "updating either block again changes nothing, in either order",
      GitExcludeBlock.skills.updated(both, entries: ["/.agents/skills/a"]) == both
        && GitExcludeBlock.mcp.updated(both, entries: ["/.codex/config.toml"]) == both)
    let grown = GitExcludeBlock.skills.updated(both, entries: ["/.agents/skills/a", "/b"])
    check(
      "a changed block is replaced where it stands",
      grown.range(of: GitExcludeBlock.skills.begin)!.lowerBound
        < grown.range(of: GitExcludeBlock.mcp.begin)!.lowerBound)
    check(
      "and removing it leaves the skills block",
      GitExcludeBlock.mcp.updated(both, entries: [])
        == GitExcludeBlock.skills.updated("*.log\n", entries: ["/.agents/skills/a"]))
  }

  static func projectFilesTrust() {
    print("\nProject files: trust")
    let codex = """
      model = "o3"

      [projects."/Users/x/Projects/apps"]
      trust_level = "trusted"

      [projects."/Users/x/Projects/other"]
      trust_level = "untrusted"

      [mcp_servers.a]
      trust_level = "trusted"
      """
    let trusted = ProjectFiles.trustedFolders(
      in: codex, table: "projects", key: "trust_level", value: "\"trusted\"")
    check("Codex's trusted folder is read", trusted == ["/Users/x/Projects/apps"])
    check(
      "a folder below it counts as trusted",
      ProjectFiles.isTrusted("/Users/x/Projects/apps/bastion", in: trusted))
    check("one beside it does not", !ProjectFiles.isTrusted("/Users/x/Projects/other", in: trusted))
    let grok =
      "[folders.\"/Users/x/a\"]\ntrusted = true\ndecided_at = 1\n\n[folders.\"/Users/x/b\"]\ntrusted = false\n"
    check(
      "Grok's trusted folder is read",
      ProjectFiles.trustedFolders(in: grok, table: "folders", key: "trusted", value: "true")
        == ["/Users/x/a"])

    let kept = """
      # kept

      [folders."/Users/x/a"]
      trusted = true
      decided_at = 1

      [other]
      trusted = true

      """
    let first = GrokFolderTrust.plan(
      existing: kept, holding: ["/Users/x/a", "/Users/x/c"], granted: [], now: 9)
    check(
      "an existing trust is not rewritten",
      first.text.hasPrefix(
        "# kept\n\n[folders.\"/Users/x/a\"]\ntrusted = true\ndecided_at = 1\n\n[other]\ntrusted = true\n"
      ))
    check("a new folder is granted", first.granted == ["/Users/x/c"])
    check(
      "the new table is the shape Grok reads",
      ProjectFiles.trustedFolders(in: first.text, table: "folders", key: "trusted", value: "true")
        == ["/Users/x/a", "/Users/x/c"])
    check("another table is untouched", first.text.contains("[other]\ntrusted = true\n"))
    let again = GrokFolderTrust.plan(
      existing: first.text, holding: ["/Users/x/a", "/Users/x/c"], granted: first.granted, now: 10)
    check("granting again changes nothing", again == first)
    let refused = GrokFolderTrust.plan(
      existing: grok, holding: ["/Users/x/a", "/Users/x/b"], granted: [], now: 9)
    check("a refusal is not overwritten", refused.text == grok)
    check("a refusal is not recorded as Bastion's grant", refused.granted.isEmpty)
    let quoted = GrokFolderTrust.plan(
      existing: nil, holding: ["/Users/x/say \"hi\""], granted: [], now: 9)
    check(
      "a quote in the path round-trips",
      ProjectFiles.trustedFolders(in: quoted.text, table: "folders", key: "trusted", value: "true")
        == ["/Users/x/say \"hi\""])
    let edited = """
      [folders."/Users/x/c"]
      trusted = true
      decided_at = 9
      note = "mine"

      """
    let withdrawn = GrokFolderTrust.plan(
      existing: edited, holding: [], granted: ["/Users/x/c"], now: 9)
    check("a table the person added to is left", withdrawn.text == edited)
    check("and it stops being Bastion's grant", withdrawn.granted.isEmpty)
    let owned = GrokFolderTrust.plan(
      existing: first.text, holding: ["/Users/x/a"], granted: ["/Users/x/c"], now: 9)
    check(
      "withdrawing a grant removes only that table",
      !owned.text.contains("/Users/x/c") && owned.text.contains("/Users/x/a")
        && owned.text.contains("[other]"))
    check("the withdrawn grant leaves the ledger", owned.granted.isEmpty)

    let directory = NSTemporaryDirectory() + "grok-trust-\(UUID().uuidString)"
    try? FileManager.default.createDirectory(
      atPath: directory, withIntermediateDirectories: true)
    let trustFile = directory + "/trusted_folders.toml"
    let ledger = directory + "/grok-trust.json"
    let applied = GrokFolderTrust.apply(
      holding: ["/r"], trustFile: trustFile, ledgerFile: ledger, now: 4)
    let appliedAgain = GrokFolderTrust.apply(
      holding: ["/r"], trustFile: trustFile, ledgerFile: ledger, now: 5)
    check(
      "applying writes one grant",
      applied == GrokFolderTrust.Outcome(added: 1, removed: 0, unread: false))
    check(
      "applying again does not rewrite it",
      appliedAgain == GrokFolderTrust.Outcome(added: 0, removed: 0, unread: false)
        && (try? String(contentsOfFile: trustFile, encoding: .utf8))?.contains("decided_at = 4")
          == true
    )
    try? FileManager.default.removeItem(atPath: directory)
  }
}

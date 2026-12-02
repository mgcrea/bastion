import Foundation

/// What the app behind a loopback server last said about itself: its `initialize` answer and
/// every list it declares, each whole. Kept on this Mac so a client connecting while the app is
/// closed can be answered without opening it, which is what every client does to every server it
/// knows when a session starts. Only a request that needs the app itself (a call, a read) opens
/// it.
///
/// A copy answers only for the app it was taken from, at the address and the version it was
/// taken at (`Stamp`), and never for a request that pages (`cursor`), since it holds every page
/// as one. `AppCatalogCopies` keeps them; `RemoteInstance` decides when one may answer.
///
/// Its own file, Foundation only, so `scripts/unit-check.swift` compiles it.
nonisolated struct AppCatalogCopy: @unchecked Sendable {
  /// What the copy was taken from. It answers only while all of it still holds: another app
  /// chosen, the endpoint edited, or the app updated, each means it may describe something else.
  struct Stamp: Equatable, Sendable {
    var bundleID: String
    var endpoint: String
    /// `CFBundleShortVersionString`.
    var version: String
    /// `CFBundleVersion`.
    var build: String
  }

  enum Answer {
    case result([String: Any])
    /// The app does not have this list: not declared in its `initialize`, or declared and
    /// answered `-32601`. Answered so, as the app would, rather than opening it to say so.
    case methodNotFound
    /// Not something this copy can answer: the app has to.
    case miss
  }

  let serverID: String
  let stamp: Stamp
  let savedAt: Date
  /// The app's `initialize` result.
  let handshake: [String: Any]
  /// Each list method's result, every page in one, `nextCursor` dropped.
  let lists: [String: [String: Any]]
  /// List methods the app declared and answered `-32601` to. Remembered, so a server declaring
  /// `resources` without the optional templates list is not opened by every client asking.
  let unimplemented: Set<String>

  /// The list methods, each with the field of its result that holds the entries and the
  /// capability that declares it.
  static let lists: [String: (field: String, capability: String)] = [
    "tools/list": ("tools", "tools"),
    "resources/list": ("resources", "resources"),
    "resources/templates/list": ("resourceTemplates", "resources"),
    "prompts/list": ("prompts", "prompts"),
  ]

  /// Whether a copy could answer this request at all. The caller has also to find nothing
  /// answering at the app's address. `notifications/initialized` is not here: Bastion answers it
  /// itself, app or no app.
  ///
  /// `modern` is the client's era: a modern client discovers (`server/discover`) and a legacy
  /// one initializes. A modern client's `initialize` is refused by Bastion itself, and a legacy
  /// client's `server/discover` goes to the app like any request the copy does not hold.
  static func mayAnswer(method: String, params: [String: Any]?, modern: Bool) -> Bool {
    switch method {
    case "initialize": return !modern
    case "server/discover": return modern
    case "ping": return true
    default: return lists[method] != nil && params?["cursor"] == nil
    }
  }

  /// The lists a handshake declares, so the ones worth saving.
  static func declaredLists(in handshake: [String: Any]) -> [String] {
    let capabilities = handshake["capabilities"] as? [String: Any] ?? [:]
    return lists.filter { capabilities[$0.value.capability] != nil }.keys.sorted()
  }

  /// The answer to a request `mayAnswer` let through, other than the handshake, which the
  /// caller takes from `handshake`.
  func answer(method: String, params: [String: Any]?) -> Answer {
    if method == "ping" { return .result([:]) }
    guard Self.lists[method] != nil, params?["cursor"] == nil else { return .miss }
    guard Self.declaredLists(in: handshake).contains(method), !unimplemented.contains(method)
    else { return .methodNotFound }
    guard let result = lists[method] else { return .miss }
    return .result(result)
  }

  /// This copy with `method`'s list replaced by `result`, as the app answered it live. Nil when
  /// nothing would change, or the handshake does not declare that list.
  func replacing(_ method: String, with result: [String: Any]) -> AppCatalogCopy? {
    guard Self.declaredLists(in: handshake).contains(method),
      result["nextCursor"] == nil,
      !(lists[method].map { NSDictionary(dictionary: $0).isEqual(to: result) } ?? false)
    else { return nil }
    var updated = lists
    updated[method] = result
    var known = unimplemented
    known.remove(method)
    return AppCatalogCopy(
      serverID: serverID, stamp: stamp, savedAt: savedAt, handshake: handshake, lists: updated,
      unimplemented: known)
  }

  /// The tools in the copy, for the facade to search.
  var tools: [[String: Any]] { lists["tools/list"]?["tools"] as? [[String: Any]] ?? [] }

  // MARK: - On disk

  var json: [String: Any] {
    [
      "serverID": serverID,
      "bundleID": stamp.bundleID, "endpoint": stamp.endpoint,
      "version": stamp.version, "build": stamp.build,
      "savedAt": savedAt.timeIntervalSince1970,
      "handshake": handshake, "lists": lists, "unimplemented": unimplemented.sorted(),
    ]
  }

  init(
    serverID: String, stamp: Stamp, savedAt: Date, handshake: [String: Any],
    lists: [String: [String: Any]], unimplemented: Set<String>
  ) {
    self.serverID = serverID
    self.stamp = stamp
    self.savedAt = savedAt
    self.handshake = handshake
    self.lists = lists
    self.unimplemented = unimplemented
  }

  init?(json: [String: Any]) {
    guard let serverID = json["serverID"] as? String,
      let bundleID = json["bundleID"] as? String, let endpoint = json["endpoint"] as? String,
      let version = json["version"] as? String, let build = json["build"] as? String,
      let savedAt = json["savedAt"] as? Double,
      let handshake = json["handshake"] as? [String: Any],
      let lists = json["lists"] as? [String: [String: Any]]
    else { return nil }
    self.init(
      serverID: serverID,
      stamp: Stamp(bundleID: bundleID, endpoint: endpoint, version: version, build: build),
      savedAt: Date(timeIntervalSince1970: savedAt), handshake: handshake, lists: lists,
      unimplemented: Set(json["unimplemented"] as? [String] ?? []))
  }

  /// The two version strings of the app at `appURL`, read from its `Info.plist` on disk each
  /// time. Not through `Bundle(url:)`, which caches the dictionary for the life of the process
  /// and would go on reporting the version the app had when Bastion first looked.
  static func versions(ofAppAt appURL: URL) -> (version: String, build: String)? {
    let plist = appURL.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plist),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { return nil }
    return (
      info["CFBundleShortVersionString"] as? String ?? "", info["CFBundleVersion"] as? String ?? ""
    )
  }
}

/// Whether anything accepts a connection at a loopback endpoint, asked without sending it a
/// request. A refused connect on loopback comes back at once, so this costs nothing next to the
/// request it saves: it is what lets a saved copy answer for a closed app without the request
/// itself having to fail first, and without anything being opened.
nonisolated enum LoopbackProbe {
  /// False only for a refusal. Anything else, including a host that is not a literal or a
  /// connect that takes longer than half a second, is not evidence the app is closed, and the
  /// request goes to it as it would have anyway.
  static func accepts(_ endpoint: URL) -> Bool {
    guard let raw = endpoint.host(percentEncoded: false) else { return true }
    let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    let port = endpoint.port ?? (endpoint.scheme?.lowercased() == "https" ? 443 : 80)

    var hints = addrinfo()
    hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
    hints.ai_socktype = SOCK_STREAM
    var info: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, String(port), &hints, &info) == 0, let address = info else {
      return true
    }
    defer { freeaddrinfo(info) }

    let fd = socket(
      address.pointee.ai_family, address.pointee.ai_socktype, address.pointee.ai_protocol)
    guard fd >= 0 else { return true }
    defer { close(fd) }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

    if connect(fd, address.pointee.ai_addr, address.pointee.ai_addrlen) == 0 { return true }
    guard errno == EINPROGRESS else { return errno != ECONNREFUSED }
    var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
    guard poll(&waiting, 1, 500) == 1 else { return true }
    var failure: Int32 = 0
    var length = socklen_t(MemoryLayout<Int32>.size)
    guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 else { return true }
    return failure != ECONNREFUSED
  }
}

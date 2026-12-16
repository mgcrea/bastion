import Foundation
import os

/// One remote server, and everyone talking to it.
///
/// The sibling of `Supervisor.Instance`, and deliberately the same shape from
/// the outside: `handle(_:era:client:)` in, a JSON-RPC frame out. Everything
/// that made the child case interesting is either absent or different here, and
/// each difference is worth saying out loud rather than discovering later.
///
/// ## What is gone
///
/// **The process.** There is nothing to spawn, so there is no pid, no backoff,
/// no restart count and no idle stop. The headline claim — one process, N
/// clients — does not apply to a server that was never Bastion's process. What
/// still applies is the other three quarters of the reason to put a gateway in
/// front of a server: the credential lives in the Keychain instead of in every
/// client's config file, each profile is its own identity, and every call
/// leaves a line in the Activity window.
///
/// **The id remapping.** The child case rewrites every client's request id into
/// the supervisor's own numbering, because one stdio pipe carries every
/// client's traffic and two clients using id `1` would otherwise be able to
/// receive each other's answers. Here each request is its own HTTP exchange and
/// its response comes back on that exchange, so ids cannot cross and rewriting
/// them would be ceremony with no hazard behind it.
///
/// ## What is new
///
/// **The rate limit is shared.** With one process per client each client spent
/// its own budget against the upstream API. Behind one profile they spend one,
/// so a client in a loop can now exhaust a limit for every other client of the
/// same profile. This is the genuine cost of sharing an identity, it has no fix
/// at this layer, and the UI says so rather than letting it be discovered.
///
/// **The endpoint is attacker-relevant.** See `RemoteEndpoint` — a URL in the
/// installed list is the analogue of a command line, and the checks that keep
/// it from becoming one run on every request rather than once at add time.
/// `nonisolated` for the same reason `Supervisor.Instance` is, and it is not a
/// formality: every method here runs on the connection's own dedicated thread,
/// and inheriting the project's default main-actor isolation would put a hop to
/// the main thread — the one drawing the menu — in the path of every request.
nonisolated final class RemoteInstance: @unchecked Sendable {
  let key: String
  private let profile: Profile
  private let server: BastionServer
  private let endpoint: URL

  /// The profile's capture mode and the app-wide lazy-tools switch, as they
  /// are NOW. Both change from the window without restarting anything, and
  /// `ProfileStore.upsert` relies on that, so they are read per request — the
  /// capture from the store's snapshot, as `BuiltinServer` does, rather than
  /// from the copy taken at spawn, which stands in only for a profile removed
  /// mid-request.
  private var liveCapture: CallCapture.Mode {
    ProfileStore.lookup(name: profile.name, server: server.id)?.capture ?? profile.capture
  }
  private var liveLazyTools: Bool { ToolFacade.isOn }

  /// The manifest variables this server marks secret — the argument names
  /// Bastion can be certain are credentials. See `CallCapture`.
  private var secretKeys: Set<String> {
    Set(server.env.filter(\.isSecret).map(\.name))
  }

  /// How long one call may take. The same generous-but-finite number the child
  /// case uses, and for the same reason: these are real API calls and a report
  /// is slow, but a request with no ceiling is a client hung forever with
  /// nothing to show.
  private static let callTimeout: TimeInterval = 180

  private struct State {
    /// The one handshake, replayed to every client — the remote analogue of
    /// "the handshake happens once, at spawn".
    var handshake: SendableJSON<[String: Any]>?
    /// `Mcp-Session-Id`, if the server issued one. A server that does not is
    /// stateless and needs none.
    var session: String?
    /// The tool names the server itself annotates as not read-only, learned
    /// from a `tools/list` that passed through. The manifest's `writeTools` is
    /// a denylist somebody wrote down; this is the server's own answer, and it
    /// covers a mutating tool added after the list was written.
    var annotatedWriteTools: Set<String> = []
    /// Set by `stop()` before the session is invalidated. A request thread can
    /// still hold this instance after an edit retired it, and creating a task
    /// on an invalidated session raises an Objective-C exception — which ends
    /// the app, not the request.
    var stopped = false
    var calls = 0
    /// Requests sent upstream and not yet answered.
    ///
    /// The same number `Supervisor.Instance` tracks, and for the same reason:
    /// it is what says whether replacing this process would turn somebody's
    /// pending call into a dropped connection. A remote request is if anything
    /// more likely to be slow, since it is a real API call over somebody
    /// else's network.
    var inFlight = 0
    var toolCatalog = RemoteToolCatalog()
    /// The last figure `facadeCatalog` handed `ToolCostStore`, so an
    /// unchanged one is not recorded again. See there.
    var recordedCost: RecordedCost?
    /// What `Activity` was last told about upstream, so it hears only of a
    /// change rather than of every call. See `noteUpstream`.
    var upstreamFailure: String?
    /// Bumped each time a handshake is stored, so `reachingApp` can tell
    /// whether the session it is about to retire is still the one its request
    /// was refused under, or a newer one another request just established.
    var handshakeEpoch = 0
    /// Whether the last request a saved copy could have answered was answered from it, so the
    /// log says when that starts rather than on every request.
    var answeringFromCopy = false
  }

  struct RecordedCost: Equatable {
    var bytes: Int
    var count: Int
    var writes: Int
    var allowWrites: Bool
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  /// One handshake at a time per profile. Two concurrent first requests is the
  /// normal case — an editor and a CLI starting together — and without this
  /// both would open their own session and one would be orphaned upstream.
  private let handshakeGate = DispatchSemaphore(value: 1)
  /// The same one-at-a-time bargain for the catalog walk, and for the same
  /// reason: two clients connecting together would otherwise each walk it.
  private let catalogGate = DispatchSemaphore(value: 1)
  /// A server that returns the same cursor forever is a hang, not a big list.
  private static let catalogPageLimit = 20
  private let session: URLSession

  init(profile: Profile, server: BastionServer) throws {
    guard let endpoint = server.endpoint else {
      throw Supervisor.SupervisorError.startFailed("\(server.id) is not a remote server")
    }
    self.profile = profile
    self.server = server
    self.endpoint = endpoint
    self.key = profile.id

    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = Self.callTimeout
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    // Bastion adds every header itself, and an implicit one is a header nobody
    // reviewed.
    configuration.httpAdditionalHeaders = [:]
    // No cache, so every answer came over a connection whose peer can be
    // judged. A cached one has no remote address, and the check after the
    // exchange refuses an answer it cannot place.
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    self.session = URLSession(configuration: configuration)

    // Before anything is sent, and before Activity claims this is running.
    try RemoteEndpoint.preflight(endpoint)

    let id = key
    let host = endpoint.host() ?? endpoint.absoluteString
    Task(priority: Activity.priority) { @MainActor in
      Activity.shared.started(
        id: id, profile: profile.name, server: server.id, pid: 0,
        allowWrites: profile.allowWrites, remoteHost: host)
    }
  }

  var clientCount: Int { state.withLock { $0.calls > 0 ? 1 : 0 } }

  /// Requests sent upstream and not yet answered.
  var pendingCount: Int { state.withLock { $0.inFlight } }

  func stop(reason: String) {
    state.withLock { $0.stopped = true }
    session.invalidateAndCancel()
    let id = key
    Task(priority: Activity.priority) { @MainActor in Activity.shared.stopped(id: id) }
    hostLog(key, .info, "remote session closed: \(reason)")
  }

  // MARK: - The one entry point

  func handle(_ incoming: [String: Any], era: Dialect.Era, client: String) throws -> Data? {
    var frame = incoming
    guard let method = frame["method"] as? String else {
      throw Supervisor.SupervisorError.malformedRequest("no method")
    }
    let clientID = frame["id"]
    let reported = Dialect.clientName(of: frame)

    let id = key
    let counts = clientID != nil
    Task(priority: Activity.priority) { @MainActor in
      Activity.shared.called(id: id, client: client, reported: reported, counts: counts)
    }

    // Never for Bastion's own callers, which budget and report over the real list. Computed
    // before the era translation below, which answers the handshake from the copy too.
    let params = frame["params"] as? [String: Any]
    let facadeApplies =
      liveLazyTools && !ToolFacade.clientDefersSchemas(client)
      && client != ServerCheck.client && ToolFacade.handles(method: method, params: params)
    var modern = false
    if case .modern = era { modern = true }
    // What the app last said about itself, when it is closed and this request only asks what it
    // offers. Every client asks every server that when a session starts, and opening each app to
    // answer it is what this is for. See `AppCatalogCopy`. Every facade call too: a search, a
    // description, and a call the facade refuses (a name it does not know, the wrong
    // dispatcher) are answered from it; a call it lets through goes on to open the app.
    let savedCopy =
      client != ServerCheck.client && clientID != nil
        && ((facadeApplies && method == "tools/call")
          || AppCatalogCopy.mayAnswer(method: method, params: params, modern: modern))
      ? copyWhileAppIsClosed() : nil

    // Era translation is identical to the child case, and for the identical
    // reason: whatever the client speaks, upstream took exactly one handshake
    // and every client is answered from it.
    if case .modern = era {
      if method == "server/discover" {
        guard let clientID else {
          throw Supervisor.SupervisorError.malformedRequest("server/discover without id")
        }
        let handshake = try savedCopy?.handshake ?? ensureHandshake()
        return try encode([
          "jsonrpc": "2.0", "id": clientID,
          "result": Dialect.discoverResult(fromHandshake: handshake, serverID: server.id),
        ])
      }
      if method == "initialize" || method == "notifications/initialized" {
        guard let clientID else { return nil }
        return try encode([
          "jsonrpc": "2.0", "id": clientID, "error": Dialect.methodNotFoundError(method),
        ])
      }
      frame = Dialect.stripModernMeta(from: frame)
    } else {
      if method == "initialize" {
        guard let clientID else {
          throw Supervisor.SupervisorError.malformedRequest("initialize without id")
        }
        let handshake = try savedCopy?.handshake ?? ensureHandshake()
        return try encode(["jsonrpc": "2.0", "id": clientID, "result": handshake])
      }
      if method == "notifications/initialized" { return nil }
    }

    // The facade. Identical in shape to `Supervisor.Instance`, deliberately, and
    // the rule itself is in `ToolFacade` so there is one of it rather than two —
    // the bargain the write gate above already makes. Before the log row and the
    // gate on purpose: `bastion_call_tool` is rewritten into the `tools/call` it
    // stood for, so the audit row, `CallCapture` and the write gate all name the
    // real tool. Never for Bastion's own callers, which budget and report over
    // the real list. Never for a client that
    // defers schemas itself either, whatever the profile says; see `ToolFacade`.
    var facadeAnswer: [String: Any]?
    /// What the catalogue would have weighed, so the saving can be measured
    /// against what actually went out rather than forecast from a stored figure.
    var facadeListedBytes = 0
    if facadeApplies {
      let catalog: [[String: Any]]
      if let savedCopy {
        // Searched and described from the copy, the app left closed. Gated as the live list
        // is, and kept out of this instance's state, which is the live session's alone.
        catalog = WriteGate.visibleTools(
          in: savedCopy.tools, declared: server.writeTools,
          annotated: WriteGate.annotatedWriteTools(in: savedCopy.tools),
          allowWrites: profile.allowWrites)
      } else {
        _ = try ensureHandshake()
        catalog = try facadeCatalog(for: method)
      }
      let writeTools = WriteGate.knownWriteTools(declared: server.writeTools, in: catalog)
      // The floor, and only on `tools/list`, exactly as in
      // `Supervisor.Instance.facadeOutcome` — a listing the declarations would
      // not meaningfully shrink is forwarded whole. It earns its keep here more
      // than anywhere: several of the remote entries in `servers.json` already
      // front their own tools, and `search`/`execute`/`docs` behind three more
      // declarations is a trade with nothing on the other side of it.
      //
      // Advertising only. A client still holding a fronted list has to go on
      // being able to call through it; see the note there.
      if method == "tools/list",
        let floor = ToolFacade.floor(
          catalog: catalog, displayName: server.displayName, summary: server.summary,
          hasWriteDispatcher: !writeTools.isEmpty)
      {
        hostLog(
          key, .info,
          floor == .tooFewTools
            ? "not fronting \(catalog.count) tool(s): too few to be worth searching"
            : "not fronting \(catalog.count) tool(s): the facade would cost as much as the list")
      } else {
        switch ToolFacade.route(
          method: method, params: frame["params"] as? [String: Any], catalog: catalog,
          writeTools: writeTools,
          displayName: server.displayName, summary: server.summary)
        {
        case .answer(let result):
          facadeAnswer = result
          if method == "tools/list" {
            facadeListedBytes = ToolFacade.listingBytes(catalog)
          }
          // Describing a real tool is the step before calling it, nearly always: start opening
          // the app now, so the call that follows waits less, or not at all. Not waited for,
          // and a failure is the call's to report.
          if savedCopy != nil, let name = params?["name"] as? String,
            name == ToolFacade.describeName,
            let wanted = (params?["arguments"] as? [String: Any])?["name"] as? String,
            ToolFacade.describe(catalog: catalog, name: wanted) != nil,
            let bundleID = AppLaunchSettings.bundleID(for: server.id)
          {
            _ = try? AppLauncher.bringUp(
              bundleID: bundleID, server: server, endpoint: endpoint, origin: key)
          }
        case .rewrite(let params): frame["params"] = params
        case .passThrough: break
        }
      }
    }

    let logID = LogStore.record(
      origin: key, frame: frame, mode: liveCapture, secretKeys: secretKeys)

    // Answered here, so the record is completed here — nothing is going upstream
    // to come back and complete it.
    if let facadeAnswer {
      guard let clientID else { return nil }
      let reply: [String: Any] = ["jsonrpc": "2.0", "id": clientID, "result": facadeAnswer]
      if let logID {
        hostCallResult(
          logID, CallCapture.result(reply, mode: liveCapture, secretKeys: secretKeys),
          failed: CallCapture.isFailure(reply))
      }
      let encoded = try encode(reply)
      // The same measurement the child path takes, and it has to be taken in
      // both: the two are genuinely two implementations of one rule, which is
      // why the rule itself lives in `ToolFacade` and only the counting is here.
      if facadeListedBytes > encoded.count {
        CallStats.shared.noteSaved(
          profile: profile.name, server: server.id, facade: facadeListedBytes - encoded.count)
      }
      return encoded
    }

    if let savedCopy, let clientID,
      let reply = reply(from: savedCopy, method: method, params: params, id: clientID)
    {
      if let logID {
        hostCallResult(
          logID, CallCapture.result(reply, mode: liveCapture, secretKeys: secretKeys),
          failed: CallCapture.isFailure(reply))
      }
      return try encode(reply)
    }

    _ = try ensureHandshake()

    // The write gate, before anything leaves the machine. A refused call is a
    // call the upstream API never sees, which is the only enforcement Bastion
    // can actually perform on a server it does not run.
    if !profile.allowWrites, method == "tools/call",
      let params = frame["params"] as? [String: Any],
      let name = params["name"] as? String, gatesCall(name)
    {
      // A gated notification is simply dropped: there is no id to answer.
      guard clientID != nil else { return nil }
      hostLog(key, .info, "refused \(name): writes are off for this profile")
      return try encode([
        "jsonrpc": "2.0", "id": clientID as Any,
        "error": [
          "code": -32601,
          "message":
            "'\(name)' changes things and writes are off for the \(profile.name) profile. Turn "
            + "'Allow writes' on in Bastion if that is what you want.",
        ],
      ])
    }

    guard clientID != nil else {
      // A notification. Sent and forgotten; there is nothing to correlate.
      _ = try? post(frame)
      return nil
    }
    // Nothing rebinds the id from here on, and that is the point: the frame
    // goes out carrying the client's own id and the answer comes back on the
    // same exchange carrying it still. The child case has to remap because one
    // pipe carries every client; one HTTP exchange carries one.

    state.withLock {
      $0.calls += 1
      $0.inFlight += 1
    }
    defer { state.withLock { $0.inFlight -= 1 } }
    let response = try postRecovering(frame)

    guard let object = try response.jsonRPC() else {
      throw Supervisor.SupervisorError.childDied("no response")
    }

    // No correlation table needed here: one HTTP exchange carries one request,
    // so the answer is in hand at the point the call was recorded.
    if let logID {
      hostCallResult(
        logID,
        CallCapture.result(object, mode: liveCapture, secretKeys: secretKeys),
        failed: CallCapture.isFailure(object))
    }

    // A whole list, as the app answers it now: what the copy for a closed app should say.
    // The copy taken at the handshake is the app at its emptiest, before it restored its
    // windows or finished starting, and clients re-list every minute while it runs.
    if params?["cursor"] == nil, let result = object["result"] as? [String: Any],
      result["nextCursor"] == nil
    {
      if method == "tools/list" {
        let frozen = SendableJSON(result)
        state.withLock { $0.toolCatalog.record(method: method, params: nil, result: frozen.value) }
      }
      updateSavedCopy(method: method, result: result)
    }

    // The upstream id is Bastion's own only for the handshake; for a relayed
    // request it is the client's, sent as-is and returned as-is.
    return try encode(filteredForWriteGate(object, method: method))
  }

  // MARK: - The facade

  /// Refresh on a live tools/list. Searches and calls reuse the last complete list.
  ///
  /// The whole list, following `nextCursor`: under a facade a client reaches a
  /// tool only through `bastion_call_tool`, so a catalog missing page two is a
  /// set of tools that have silently ceased to exist.
  ///
  /// This is also the only chance to measure what a remote profile costs when
  /// the facade is on. `filteredForWriteGate` takes that figure off a client's
  /// own `tools/list` as it passes, and with the facade in front of it no such
  /// reply ever passes — so without this the detail pane would go blank for
  /// exactly the profiles where the number is most worth reading.
  private func ensureCatalog(for method: String) throws -> [[String: Any]] {
    if let held = state.withLock({ $0.toolCatalog.cached(for: method) })?.value { return held }
    catalogGate.wait()
    defer { catalogGate.signal() }
    if let held = state.withLock({ $0.toolCatalog.cached(for: method) })?.value { return held }

    guard let listed = try walk("tools/list", send: { try self.postRecovering($0) }),
      let catalog = listed["tools"] as? [[String: Any]]
    else {
      throw Supervisor.SupervisorError.startFailed("the server would not list its tools")
    }
    let frozen = SendableJSON(listed)
    state.withLock {
      $0.toolCatalog.record(method: "tools/list", params: nil, result: frozen.value)
    }
    hostLog(key, .info, "catalog: \(catalog.count) tool(s) behind the facade")
    if listed["nextCursor"] == nil { updateSavedCopy(method: "tools/list", result: listed) }
    return catalog
  }

  /// The catalog as this profile is allowed to see it, and the measurement of
  /// it.
  ///
  /// After the gate rather than before, which is the rule
  /// `filteredForWriteGate` already states: the figure has to be the list this
  /// profile's gate produces, not the one upstream sent.
  private func facadeCatalog(for method: String) throws -> [[String: Any]] {
    let catalog = try ensureCatalog(for: method)
    let learned = WriteGate.annotatedWriteTools(in: catalog)
    if !learned.isEmpty { state.withLock { $0.annotatedWriteTools.formUnion(learned) } }
    let visible = WriteGate.visibleTools(
      in: catalog, declared: server.writeTools,
      annotated: state.withLock { $0.annotatedWriteTools }, allowWrites: profile.allowWrites)

    let bytes = ToolFacade.listingBytes(visible)
    let profileID = profile.id
    let allowWrites = profile.allowWrites
    let count = visible.count
    // Counted over what is VISIBLE, which is what the client is served and so
    // what the figure beside it describes. For a writes-off profile the gate has
    // already removed them and this is legitimately zero.
    let writes = WriteGate.knownWriteTools(declared: server.writeTools, in: visible).count
    // Recorded when the figure moves, not on every call. This runs for each
    // search, describe and call the facade answers, and every record is a hop
    // to the main actor and a write of the store to disk for a number that
    // has not changed since the session's catalog was fetched. The child path
    // records once per spawn; this is the same, plus a change in what the gate
    // lets through.
    let figure = RecordedCost(bytes: bytes, count: count, writes: writes, allowWrites: allowWrites)
    let changed = state.withLock { current -> Bool in
      guard current.recordedCost != figure else { return false }
      current.recordedCost = figure
      return true
    }
    if changed {
      Task { @MainActor in
        ToolCostStore.shared.record(
          profileID: profileID, bytes: bytes, toolCount: count, partial: false, version: nil,
          allowWrites: allowWrites, writeToolCount: writes)
      }
    }
    return visible
  }

  // MARK: - The saved copy, for an app that is closed

  /// The saved copy of what the app behind this server offers, when nothing answers at its
  /// address now. Nil otherwise, including whenever the app is up: a running app always answers
  /// for itself.
  ///
  /// Finding it closed also retires whatever session this instance held with it: the next
  /// request that needs the app opens it and handshakes again, which is what the session
  /// recovery in `reachingApp` would have done had the request gone out and been refused.
  private func copyWhileAppIsClosed() -> AppCatalogCopy? {
    // Cheapest first: a running app, the usual case, costs a dictionary lookup and a connect,
    // and the app's Info.plist is read only once it is found closed.
    guard AppLaunchSettings.applies(to: endpoint),
      let bundleID = AppLaunchSettings.bundleID(for: server.id),
      let copy = AppCatalogCopies.saved(for: key)
    else { return nil }
    let epoch = state.withLock { $0.handshakeEpoch }
    guard !LoopbackProbe.accepts(endpoint) else {
      state.withLock { $0.answeringFromCopy = false }
      return nil
    }
    guard AppCatalogCopies.isCurrent(copy, bundleID: bundleID, endpoint: endpoint) else {
      return nil
    }
    let started = state.withLock { current -> Bool in
      // A session another request established since the probe is that request's.
      if current.handshakeEpoch == epoch {
        current.session = nil
        current.handshake = nil
        current.toolCatalog = RemoteToolCatalog()
        current.annotatedWriteTools = []
      }
      let already = current.answeringFromCopy
      current.answeringFromCopy = true
      return !already
    }
    if started {
      hostLog(
        key, .info,
        "\(AppLaunchSettings.appName(bundleID: bundleID) ?? server.displayName) is not "
          + "running: answering what it offers from what it said on "
          + "\(copy.savedAt.formatted(date: .abbreviated, time: .shortened)), and opening it "
          + "for the first call")
    }
    return copy
  }

  /// The reply a saved copy gives to `method`, or nil when the app has to answer it.
  private func reply(
    from copy: AppCatalogCopy, method: String, params: [String: Any]?, id: Any
  ) -> [String: Any]? {
    switch copy.answer(method: method, params: params) {
    case .miss: return nil
    case .methodNotFound:
      return ["jsonrpc": "2.0", "id": id, "error": Dialect.methodNotFoundError(method)]
    case .result(let result):
      // Through the same gate as a live list, its annotations used and not kept: what this
      // instance learns about the server comes from the server.
      return WriteGate.filter(
        ["jsonrpc": "2.0", "id": id, "result": result], method: method,
        declared: server.writeTools, annotated: [], allowWrites: profile.allowWrites
      ).response
    }
  }

  /// Saves what the app offers now, after a live handshake, so the next client to connect
  /// while it is closed is answered without opening it. Every list the handshake declares,
  /// every page, sent outside the recovery path: the app answering is the premise, and a request
  /// failing here opens nothing. A list that fails is left out, and the rest saved: asked for
  /// while the app is closed, that one list opens it. The optional templates list answered with
  /// any error is taken as not implemented, which is what a server means by it.
  ///
  /// Off the request's thread. It waits on nothing the request needs.
  private func refreshSavedCopy(handshake: [String: Any]) {
    guard AppLaunchSettings.applies(to: endpoint),
      let bundleID = AppLaunchSettings.bundleID(for: server.id)
    else { return }
    let frozen = SendableJSON(handshake)
    DispatchQueue.global(qos: .utility).async { [self] in
      guard let stamp = AppCatalogCopies.stamp(bundleID: bundleID, endpoint: endpoint) else {
        return
      }
      var lists: [String: [String: Any]] = [:]
      var unimplemented: Set<String> = []
      for method in AppCatalogCopy.declaredLists(in: frozen.value) {
        do {
          if let result = try walk(method, send: { try self.post($0) }) {
            // Cut short at the page limit: not the whole list, so not served as one.
            if result["nextCursor"] == nil { lists[method] = result }
          } else {
            unimplemented.insert(method)
          }
        } catch {
          if method == "resources/templates/list" {
            unimplemented.insert(method)
          } else {
            hostLog(
              key, .info,
              "left \(method) out of the saved copy: \(error.localizedDescription)")
          }
        }
      }
      AppCatalogCopies.save(
        AppCatalogCopy(
          serverID: server.id, stamp: stamp, savedAt: Date(), handshake: frozen.value,
          lists: lists, unimplemented: unimplemented),
        for: key)
    }
  }

  /// A whole list the app just answered live, put in its saved copy, which then says what the
  /// app offers now rather than what it offered at the handshake. Only into a copy already
  /// saved, and for a list its handshake declares.
  private func updateSavedCopy(method: String, result: [String: Any]) {
    guard AppCatalogCopy.lists[method] != nil, AppLaunchSettings.applies(to: endpoint),
      AppLaunchSettings.bundleID(for: server.id) != nil
    else { return }
    AppCatalogCopies.update(key: key, method: method, result: result)
  }

  /// Every page of a list method, as one result with `nextCursor` dropped, or kept when the
  /// walk stopped at the page limit with more to come. Nil when the server
  /// answers `-32601`: it declared the capability and does not have this list, which the
  /// optional `resources/templates/list` is allowed to do.
  private func walk(_ method: String, send: ([String: Any]) throws -> Response) throws
    -> [String: Any]?
  {
    guard let field = AppCatalogCopy.lists[method]?.field else {
      throw Supervisor.SupervisorError.malformedRequest("\(method) is not a list")
    }
    var first: [String: Any]?
    var collected: [[String: Any]] = []
    var cursor: String?
    var pages = 0
    repeat {
      var params: [String: Any] = [:]
      if let cursor { params["cursor"] = cursor }
      let request: [String: Any] = [
        "jsonrpc": "2.0", "id": "bastion-catalog-\(pages)", "method": method, "params": params,
      ]
      guard let object = try send(request).jsonRPC() else {
        throw Supervisor.SupervisorError.startFailed("the server did not answer \(method)")
      }
      if pages == 0, let error = object["error"] as? [String: Any],
        error["code"] as? Int == Dialect.methodNotFound
      {
        return nil
      }
      guard let payload = object["result"] as? [String: Any],
        let entries = payload[field] as? [[String: Any]]
      else {
        throw Supervisor.SupervisorError.startFailed("the server would not answer \(method)")
      }
      if first == nil { first = payload }
      collected += entries
      cursor = payload["nextCursor"] as? String
      pages += 1
    } while cursor != nil && pages < Self.catalogPageLimit

    if cursor != nil {
      hostLog(
        key, .error,
        "stopped at \(method) page \(pages): the server keeps asking for another")
    }
    var whole = first ?? [:]
    whole[field] = collected
    whole["nextCursor"] = cursor
    return whole
  }

  // MARK: - The handshake, once

  private func ensureHandshake() throws -> [String: Any] {
    if let existing = state.withLock({ $0.handshake })?.value { return existing }

    handshakeGate.wait()
    defer { handshakeGate.signal() }
    if let existing = state.withLock({ $0.handshake })?.value { return existing }

    let request: [String: Any] = [
      "jsonrpc": "2.0", "id": "bastion-init", "method": "initialize",
      "params": [
        // The dialect the SERVER speaks, from the manifest — never whatever a
        // client asked for. `Dialect` translates between the two, and
        // conflating them here is how a server is handed a version it has
        // never heard of.
        "protocolVersion": server.dialect.rawValue,
        "capabilities": [:],
        "clientInfo": ["name": "bastion", "version": AppInfo.version],
      ],
    ]

    let response = try postRecovering(request, isHandshake: true)
    guard let object = try response.jsonRPC() else {
      throw Supervisor.SupervisorError.startFailed("the server did not answer initialize")
    }
    if let error = object["error"] as? [String: Any] {
      let message = (error["message"] as? String) ?? "\(error)"
      throw Supervisor.SupervisorError.startFailed("initialize was refused: \(message)")
    }
    guard let result = object["result"] as? [String: Any] else {
      throw Supervisor.SupervisorError.startFailed("initialize returned no result")
    }

    let frozen = SendableJSON(result)
    let issued = response.sessionID
    state.withLock {
      $0.handshake = frozen
      $0.handshakeEpoch += 1
      if let issued { $0.session = issued }
    }

    // The same drift line the child case logs, and the same reason to want it:
    // the manifest said 2025-06-18 for every server until a live handshake
    // proved otherwise. This entry's dialect is unmeasured, so this is the
    // first thing that has ever measured it.
    let negotiated = (result["protocolVersion"] as? String) ?? "unknown"
    if negotiated != server.dialect.rawValue {
      hostLog(
        key, .info,
        "dialect drift: manifest says \(server.dialect.rawValue), \(server.id) negotiated "
          + "\(negotiated)")
    }
    let id = key
    Task(priority: Activity.priority) { @MainActor in
      Activity.shared.negotiated(id: id, dialect: negotiated)
    }

    // The notification the spec asks for after a legacy handshake. Best effort:
    // a server that does not want it answers 202 or 405 and neither is a
    // reason to fail a handshake that already succeeded.
    _ = try? post(["jsonrpc": "2.0", "method": "notifications/initialized"])
    refreshSavedCopy(handshake: result)
    return result
  }

  // MARK: - The write gate

  /// `WriteGate.gatesCall`, against this server's catalog. For a remote server
  /// with no `writeTools` the annotations are the whole gate, so a fresh
  /// instance that had not yet seen a `tools/list` used to forward everything.
  private func gatesCall(_ name: String) -> Bool {
    let (refused, learned) = WriteGate.gatesCall(
      name, declared: server.writeTools,
      annotated: state.withLock { $0.annotatedWriteTools },
      catalog: { try ensureCatalog(for: "tools/call") })
    if !learned.isEmpty { state.withLock { $0.annotatedWriteTools.formUnion(learned) } }
    return refused
  }

  /// Hide the gated tools from `tools/list`, and learn the server's own
  /// annotations while passing them.
  ///
  /// The rule itself lives in `WriteGate`, which is a pure function and has a
  /// test. What stays here is the only part that is not: the per-profile state
  /// the annotations accumulate into, and the log line.
  private func filteredForWriteGate(_ object: [String: Any], method: String) -> [String: Any] {
    let declared = server.writeTools
    let annotated = state.withLock { $0.annotatedWriteTools }
    let (response, learned) = WriteGate.filter(
      object, method: method, declared: declared, annotated: annotated,
      allowWrites: profile.allowWrites)

    if !learned.isEmpty {
      state.withLock { $0.annotatedWriteTools.formUnion(learned) }
    }
    if let before = (object["result"] as? [String: Any])?["tools"] as? [[String: Any]],
      let after = (response["result"] as? [String: Any])?["tools"] as? [[String: Any]],
      after.count != before.count
    {
      hostLog(key, .info, "write gate hid \(before.count - after.count) tool(s) from tools/list")
    }

    // What this client is about to receive, recorded for the detail pane. A
    // remote server has no spawn to hang a measurement off, so a reply on its
    // way past is the only chance to take one. After the filter rather than
    // before: the figure has to be the list this profile's gate produces, not
    // the one upstream sent.
    if method == "tools/list", let result = response["result"] as? [String: Any],
      let entries = result["tools"] as? [[String: Any]]
    {
      let bytes = ToolFacade.listingBytes(entries)
      let partial = result["nextCursor"] != nil
      let profileID = profile.id
      let allowWrites = profile.allowWrites
      let writes = WriteGate.knownWriteTools(declared: server.writeTools, in: entries).count
      // Counted here: the task runs on the main actor, and `entries` is not
      // Sendable, so it may not follow.
      let count = entries.count
      Task { @MainActor in
        ToolCostStore.shared.record(
          profileID: profileID, bytes: bytes, toolCount: count, partial: partial,
          version: nil, allowWrites: allowWrites, writeToolCount: writes)
      }
    }
    return response
  }

  // MARK: - HTTP

  private struct Response {
    let status: Int
    let body: Data
    let contentType: String
    let sessionID: String?
    /// `WWW-Authenticate`, kept for the one sentence that depends on it: a 401
    /// naming `resource_metadata` is a server asking to be signed in to, not
    /// one refusing a key.
    var challenge: String? = nil

    /// One JSON-RPC object, however it arrived.
    ///
    /// A Streamable HTTP server may answer a single request with an SSE stream,
    /// and Bastion's own front door emits a single JSON object and never a
    /// stream — a limitation the README already states for the child case and
    /// which reaches a second transport here rather than becoming a new one.
    /// So the stream is read to its end and collapsed to the one response that
    /// answers the request; notifications and progress events on the way are
    /// dropped, because there is nowhere to forward them to.
    func jsonRPC() throws -> [String: Any]? {
      if contentType.contains("text/event-stream") {
        for payload in ServerSentEvents.dataPayloads(in: body) {
          guard
            let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
          else { continue }
          // The answer is the frame carrying an id; everything else on the
          // stream is a notification with no client to receive it.
          if object["id"] != nil, object["result"] != nil || object["error"] != nil {
            return object
          }
        }
        return nil
      }
      guard !body.isEmpty else { return nil }
      return try JSONSerialization.jsonObject(with: body) as? [String: Any]
    }

  }

  /// `post`, and the two upstream answers with an unambiguous recovery.
  ///
  /// Every request Bastion makes upstream goes through this: a client's, the
  /// handshake and the catalog walk. Only a client's used to, so a session that
  /// expired before the first `tools/call` failed the catalog fetch that call
  /// triggers, and on a writes-off profile that failure reads as "writes are
  /// off" for a read tool, every time, until something else went upstream.
  ///
  /// It is also the one place that knows whether upstream answered, so it is
  /// what tells `Activity`. A refused refresh, a second 401 or a 500 all throw
  /// out of here, and the row stops claiming the server will answer.
  private func postRecovering(_ frame: [String: Any], isHandshake: Bool = false) throws
    -> Response
  {
    do {
      let response = try recovering(frame, isHandshake: isHandshake)
      noteUpstream(failure: nil)
      return response
    } catch {
      noteUpstream(failure: error.localizedDescription)
      throw error
    }
  }

  /// Tells `Activity` when upstream starts or stops answering. Only on a
  /// change: this runs on every request, and each report is a hop to the main
  /// actor.
  private func noteUpstream(failure: String?) {
    let changed = state.withLock { current -> Bool in
      guard current.upstreamFailure != failure else { return false }
      current.upstreamFailure = failure
      return true
    }
    guard changed else { return }
    if let failure { hostLog(key, .error, "upstream failing: \(failure)") }
    let id = key
    Task(priority: Activity.priority) { @MainActor in
      Activity.shared.upstream(id: id, failure: failure)
    }
  }

  private func recovering(_ frame: [String: Any], isHandshake: Bool) throws -> Response {
    var response: Response
    let epoch = state.withLock { $0.handshakeEpoch }
    do {
      response = try post(frame, isHandshake: isHandshake)
    } catch Supervisor.SupervisorError.unreachable(let detail) {
      response = try reachingApp(frame, isHandshake: isHandshake, detail: detail, epoch: epoch)
    }

    // A 401 on an OAuth profile is the ordinary end of a token's life, not a
    // failure. Refresh and retry exactly once: twice would be a loop against a
    // server that answers 401 to everything, and the second answer is the one
    // worth showing the user.
    if response.status == 401,
      let known = CredentialStore.readTokens(profile: profile.name, server: server.id)
    {
      hostLog(key, .info, "upstream 401 — refreshing the token and retrying once")
      _ = try RemoteOAuthSession.shared.refresh(profile: profile, server: server, known: known)
      response = try post(frame, isHandshake: isHandshake, hasRetriedAuth: true)
    }

    // A stale session is the one upstream failure with an unambiguous recovery,
    // and the spec names it: 404 to a request carrying `Mcp-Session-Id` means
    // start a new session. Once, never in a loop — a server answering 404 to
    // everything would otherwise turn one request into an infinite handshake.
    if !isHandshake, response.status == 404, state.withLock({ $0.session != nil }) {
      hostLog(key, .info, "session expired upstream, handshaking again")
      state.withLock {
        $0.session = nil
        $0.handshake = nil
        // Beside the handshake, for the child case's reason: a new session may
        // be a different tool surface, and a stale catalog would deny a tool
        // that now exists.
        $0.toolCatalog = RemoteToolCatalog()
      }
      _ = try ensureHandshake()
      response = try post(frame)
    }
    return response
  }

  // MARK: - The app behind a loopback server

  /// A loopback server refused the connection: say so in a sentence that can
  /// be acted on, or, when the person chose an app to open for it, open the
  /// app and send the request again once its server answers.
  ///
  /// Only ever after `.unreachable`, which proves nothing was delivered, so
  /// sending the frame again cannot run a tool twice.
  ///
  /// Never takes `handshakeGate` itself. A handshake lands here already holding
  /// it, from `ensureHandshake`, and is retried in place; any other request
  /// goes through `ensureHandshake`, which takes the gate and comes back here
  /// as a handshake. Calling `ensureHandshake` from the first case would wait
  /// on a gate this thread holds.
  ///
  /// `epoch` is the handshake the request was sent under, so a session another
  /// request established after the app came back is not retired with it.
  private func reachingApp(
    _ frame: [String: Any], isHandshake: Bool, detail: String, epoch: Int
  ) throws -> Response {
    // A server somewhere else is nobody's app to open, and its sentence stays
    // the one it always was.
    guard AppLaunchSettings.applies(to: endpoint) else {
      throw Supervisor.SupervisorError.unreachable(detail)
    }
    guard let bundleID = AppLaunchSettings.bundleID(for: server.id) else {
      throw Supervisor.SupervisorError.appUnavailable(
        "Nothing answers at \(endpoint.absoluteString). If \(server.displayName) is an app on "
          + "this Mac, it is probably not open: open it, or turn on “Open the app when a client "
          + "needs it” for this server in Bastion.")
    }

    guard isHandshake else {
      // Established, and the app has gone since: whatever answers next is a
      // new process, which knows neither this session nor, perhaps, these
      // tools. Retired as the expired-session recovery above retires them.
      state.withLock {
        guard $0.handshakeEpoch == epoch else { return }
        $0.session = nil
        $0.handshake = nil
        $0.toolCatalog = RemoteToolCatalog()
      }
      _ = try ensureHandshake()
      return try post(frame)
    }

    let deadline = try AppLauncher.bringUp(
      bundleID: bundleID, server: server, endpoint: endpoint, origin: key)
    while true {
      do {
        let response = try post(frame, isHandshake: true)
        AppLauncher.answered(bundleID: bundleID)
        return response
      } catch Supervisor.SupervisorError.unreachable {
        try AppLauncher.check(bundleID: bundleID)
        guard Date() < deadline else {
          AppLauncher.gaveUp(bundleID: bundleID)
          let name = AppLaunchSettings.appName(bundleID: bundleID) ?? server.displayName
          throw Supervisor.SupervisorError.appUnavailable(
            "\(name) did not answer at \(endpoint.absoluteString) within "
              + "\(Int(AppLaunchLedger.readyWindow))s of being opened. Check that its MCP server "
              + "is switched on in its settings.")
        }
        Thread.sleep(forTimeInterval: 0.25)
      } catch let error as Supervisor.SupervisorError {
        // It answered over HTTP, if only to refuse: the app is up, and the
        // refusal is the client's to read. Anything else (this instance
        // stopped, a refused redirect, a preflight) says nothing about the
        // app, and leaves the ledger, and any cooldown in it, as it was.
        switch error {
        case .remoteRefused, .timedOut: AppLauncher.answered(bundleID: bundleID)
        default: break
        }
        throw error
      }
    }
  }

  /// One request, sent and waited for on this thread.
  ///
  /// Blocking on purpose. `Supervisor.call` runs on the connection's own
  /// dedicated thread precisely so that waiting costs a thread rather than a
  /// slot in a bounded pool, and an async hop here would put this back on the
  /// cooperative pool the child case was moved off.
  private func post(_ frame: [String: Any], isHandshake: Bool = false, hasRetriedAuth: Bool = false)
    throws -> Response
  {
    // Every request, not just the first. A name that passed at add time can
    // resolve somewhere else now, which is the rebinding shape the gateway's
    // own Host check exists for, pointed outward.
    try RemoteEndpoint.preflight(endpoint)

    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.timeoutInterval = Self.callTimeout
    request.httpBody = try JSONSerialization.data(withJSONObject: frame)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    request.setValue(server.dialect.rawValue, forHTTPHeaderField: "MCP-Protocol-Version")
    if let session = state.withLock({ $0.session }) {
      request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id")
    }
    // The profile's own headers last, so a manifest sink always wins over a
    // default set above it — and never the other way round, which would let a
    // default silently replace a credential.
    for (name, value) in ProfileEnvironment.headers(for: profile, server: server) {
      request.setValue(value, forHTTPHeaderField: name)
    }
    // And OAuth last of all, because an authorized profile is authorized: a
    // stale typed key left in the Keychain must not quietly win over a token
    // the user granted more recently, which would show as "I authorized this
    // and it still says my credential is wrong". The profile editor says which
    // one is in force, and signing out is what hands the key back its job.
    //
    // Refreshes inline if it is due. That needs no human, unlike authorizing.
    if let bearer = try RemoteOAuthSession.shared.authorizationHeader(
      profile: profile, server: server)
    {
      request.setValue(bearer, forHTTPHeaderField: "Authorization")
    }

    let semaphore = DispatchSemaphore(value: 0)
    let outcome = OSAllocatedUnfairLock<Result<Response, Error>?>(initialState: nil)
    let host = endpoint.host() ?? ""
    let collector = MetricsCollector()

    // Checked and created under one lock, so `stop()` cannot invalidate the
    // session between the two.
    let session = self.session
    let prepared = request
    let created = state.withLock { current -> URLSessionDataTask? in
      guard !current.stopped else { return nil }
      return session.dataTask(with: prepared) { data, response, error in
        let result: Result<Response, Error>
        defer {
          outcome.withLock { $0 = result }
          semaphore.signal()
        }
        // A refused connection kept apart from every other failure: it is the
        // one that proves the request was never delivered, so the one
        // `reachingApp` may open an app on and send again.
        if let error = error as? URLError, error.code == .cannotConnectToHost {
          result = .failure(Supervisor.SupervisorError.unreachable(error.localizedDescription))
          return
        }
        if let error {
          result = .failure(Supervisor.SupervisorError.startFailed(error.localizedDescription))
          return
        }
        guard let http = response as? HTTPURLResponse else {
          result = .failure(Supervisor.SupervisorError.childDied("no HTTP response"))
          return
        }
        // A refused redirect: the more specific fact, and it would otherwise
        // surface as whatever partial response the refusal produced.
        if let refusal = collector.refusal {
          result = .failure(refusal)
          return
        }
        result = .success(
          Response(
            status: http.statusCode,
            body: data ?? Data(),
            contentType: (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased(),
            sessionID: http.value(forHTTPHeaderField: "Mcp-Session-Id"),
            challenge: http.value(forHTTPHeaderField: "WWW-Authenticate")))
      }
    }
    guard let task = created else {
      throw Supervisor.SupervisorError.childDied("this server was stopped")
    }
    task.delegate = collector
    task.resume()

    guard semaphore.wait(timeout: .now() + Self.callTimeout + 5) == .success else {
      task.cancel()
      throw Supervisor.SupervisorError.timedOut(seconds: Int(Self.callTimeout))
    }
    guard let result = outcome.withLock({ $0 }) else {
      throw Supervisor.SupervisorError.childDied("no response")
    }
    let response = try result.get()

    // The address the connection actually landed on, judged before a single
    // byte of the body is handed back. Too late to stop the request — which is
    // why `preflight` runs first — in time to refuse the answer. Here rather
    // than in the completion handler, because the metrics that carry the
    // address are not promised to arrive before it: judged there, a late
    // callback meant nothing was judged at all.
    try RemoteEndpoint.verify(
      connectedTo: collector.remoteAddresses(waitingUpTo: 2), host: host)

    // 202 is the spec's answer to a notification, and it carries no body.
    if response.status == 202 { return response }
    // 404 on a session, and 401 on an OAuth profile, are both handled by
    // `postRecovering`, the only place that knows whether there is a session
    // to retire or a token to refresh. Returned rather than thrown so the
    // retry can happen; a second 401 comes back through here and is thrown
    // properly. A handshake has no session to retire, but its token can have
    // died as surely as any other request's.
    if response.status == 404, !isHandshake { return response }
    if response.status == 401, !hasRetriedAuth,
      CredentialStore.readTokens(profile: profile.name, server: server.id) != nil
    {
      return response
    }

    guard (200..<300).contains(response.status) else {
      throw Self.upstreamError(
        response, server: server, profile: profile.name,
        signedIn: CredentialStore.readTokens(profile: profile.name, server: server.id) != nil)
    }
    return response
  }

  /// The sentence a client sees when the far end refuses.
  ///
  /// Every one of these reaches the client as HTTP 200 carrying a JSON-RPC
  /// error, the same way `Supervisor.SupervisorError` already does, because a 500 renders
  /// in a client as "connection failed" — the least informative possible
  /// rendering of a sentence that says exactly what to do.
  private static func upstreamError(
    _ response: Response, server definition: BastionServer, profile: String, signedIn: Bool
  ) -> Supervisor.SupervisorError {
    let server = definition.id
    switch response.status {
    // A profile that never signed in, refused by a server that says where to
    // sign in. Telling this person to check a key sent them to replace a
    // placeholder they only typed because the form wanted a variable.
    case 401
    where !signedIn
      && RemoteOAuth.resourceMetadataURL(fromChallenge: response.challenge ?? "") != nil:
      if definition.authModes.contains(where: { $0.kind == .oauth }) {
        return .remoteRefused(
          "\(server) needs the \(profile) profile signed in (HTTP 401). Open the profile in "
            + "Bastion and choose Sign in.")
      }
      return .remoteRefused(
        "\(server) asks for an OAuth sign in (HTTP 401), and its entry in Bastion does not offer "
          + "one. Edit the server, turn on Sign in with OAuth, then sign the \(profile) profile "
          + "in.")
    case 401, 403:
      return .remoteRefused(
        "\(server) refused the \(profile) profile's credential (HTTP \(response.status)). Check "
          + "it in Bastion — for an expired or revoked key, replacing it is the whole fix.")
    case 429:
      return .remoteRefused(
        "\(server) is rate limiting the \(profile) profile. Every client sharing this profile "
          + "shares one budget upstream, so another client may be spending it.")
    case 500...599:
      return .remoteRefused(
        "\(server) returned HTTP \(response.status) — that is their end, not Bastion's")
    default:
      return .remoteRefused("\(server) returned HTTP \(response.status)")
    }
  }

  private func encode(_ frame: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: frame)
  }
}

/// Two jobs, both about where the request actually went.
///
/// **Redirects.** `URLSession` follows them by default and replays the original
/// headers while doing it, which for this request means replaying the profile's
/// credential at whatever host the redirect names. That is the ordinary way an
/// API token is stolen, so a redirect off the endpoint's own origin is refused
/// outright rather than followed without the header: a cross-origin redirect on
/// an MCP endpoint has no legitimate reading, and failing loudly beats
/// succeeding against somewhere unexpected.
///
/// **The addresses.** `URLSessionTaskTransactionMetrics.remoteAddress` is the
/// only place the resolved peer is observable, and it is populated once the
/// exchange is over — which is exactly when `RemoteEndpoint.verify` wants it.
/// Every hop is kept, not just the last: judging only the final one would miss
/// a same-origin redirect that landed somewhere it should not have.
private nonisolated final class MetricsCollector:
  NSObject, URLSessionTaskDelegate, @unchecked Sendable
{
  private struct State {
    var addresses: [String] = []
    var refusal: Error?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Signalled once the metrics are in, which may be after the completion
  /// handler has run.
  private let collected = DispatchSemaphore(value: 0)

  /// Every hop's peer, or nil if the metrics did not arrive in time.
  func remoteAddresses(waitingUpTo seconds: TimeInterval) -> [String]? {
    guard collected.wait(timeout: .now() + seconds) == .success else { return nil }
    collected.signal()
    return state.withLock { $0.addresses }
  }
  var refusal: Error? { state.withLock { $0.refusal } }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    let from = task.originalRequest?.url
    guard let to = request.url else {
      completionHandler(nil)
      return
    }
    let sameOrigin =
      from?.scheme?.lowercased() == to.scheme?.lowercased()
      && from?.host()?.lowercased() == to.host()?.lowercased()
      && from?.port == to.port
    guard sameOrigin else {
      state.withLock {
        $0.refusal = RemoteEndpoint.EndpointError.crossOriginRedirect(
          from: from?.host() ?? "the endpoint", to: to.host() ?? to.absoluteString)
      }
      completionHandler(nil)
      return
    }
    // Same origin, so the credential is going where it was already going. The
    // address still gets judged like every other hop.
    completionHandler(request)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    didFinishCollecting metrics: URLSessionTaskMetrics
  ) {
    let seen = metrics.transactionMetrics.compactMap { $0.remoteAddress }.filter { !$0.isEmpty }
    state.withLock { $0.addresses.append(contentsOf: seen) }
    collected.signal()
  }
}

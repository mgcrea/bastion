import Foundation
import os

/// Where one client's progress frames go, already encoded and already carrying
/// that client's own token.
///
/// `Data` rather than a dictionary so a payload can be forwarded exactly as it
/// arrived, without being re-serialised into somebody else's JSON — the same
/// rule `filteredForWriteGate` states for results.
///
/// Nil for every request that did not ask for progress, and for every request
/// Bastion makes on its own behalf. Called from the child's reader thread, so
/// whatever is behind it must not block: see `HTTPStream.send`.
typealias ProgressSink = @Sendable (Data) -> Void

/// One supervised child per `(profile, server)`, many clients per child.
///
/// This is the inversion. `cupertino/apps/apple/Cupertino/ServerHost.swift:16`
/// states the opposite design outright — one accepted connection maps to one
/// server process, "because a process per connection keeps their state, their
/// crashes and their write permissions separate" — and every one of those three
/// reasons has to be answered here rather than waved at:
///
/// - **state** — the 2026-07-28 spec went stateless-first, so a request no
///   longer depends on which instance saw the last one. For the servers still
///   on the old dialect (all ten of them today) `Dialect` fronts them with the
///   new protocol and the handshake happens once, here, not per client.
/// - **crashes** — a supervisor with backoff and a circuit breaker, and the
///   blast radius reported rather than hidden: when a child dies, every client
///   waiting on it is told, and the Activity window records how many that was.
/// - **write permissions** — per profile, not per process. Two profiles of the
///   same server can differ on their write gate, which is strictly more
///   expressive than a process boundary was.
///
/// What is genuinely lost is isolation between two clients of the *same
/// profile*. That is the trade, and it is the right one: two clients of the
/// same profile are the same identity with the same permissions, which is
/// exactly the case where a second process bought nothing but memory.
nonisolated final class Supervisor: @unchecked Sendable {
  static let shared = Supervisor()

  enum SupervisorError: LocalizedError {
    case unknownServer(String)
    case serverDisabled(String)
    /// A custom server that arrived from another Mac through iCloud and has
    /// not been allowed here. See `ServerApprovals`.
    case awaitingApproval(server: String, from: String)
    /// Which custom servers are allowed here could not be read, so none runs.
    case approvalsUnreadable(String)
    case unknownProfile(profile: String, server: String)
    case notConfigured(profile: String, missing: [String])
    case startFailed(String)
    /// A remote server answered, and the answer was no.
    ///
    /// Its own case rather than `startFailed` because there is nothing to
    /// start: "could not start the server" in front of "Stripe refused your
    /// key" describes a step that does not exist and sends the reader looking
    /// for a process. The detail is already a whole sentence, so this adds
    /// nothing to it.
    case remoteRefused(String)
    /// Nothing accepted the connection, so the request never reached the
    /// server. Its own case, because it is the one failure a request can be
    /// sent again after: `RemoteInstance` opens the app behind a loopback
    /// server on it, and retries only this.
    case unreachable(String)
    /// The app behind a loopback server is not running, or is and does not
    /// answer, or could not be opened. The detail is the whole sentence.
    case appUnavailable(String)
    case circuitOpen(profile: String, until: Date)
    case childDied(String)
    case timedOut(seconds: Int)
    case malformedRequest(String)

    var errorDescription: String? {
      switch self {
      case .unknownServer(let id):
        return "no server '\(id)' — Bastion only runs the servers you have installed"
      case .serverDisabled(let id):
        return
          "'\(id)' is switched off in Bastion. Its profiles and credentials are untouched — turn "
          + "it back on in the Bastion window"
      case .awaitingApproval(let server, let from):
        return
          "\(server) arrived from \(from) through iCloud and has not been allowed on this Mac. "
          + "Open Bastion and allow it there."
      case .approvalsUnreadable(let server):
        return
          "\(server) is a custom server, and Bastion could not read which custom servers are "
          + "allowed on this Mac, so it does not run until it can. Bastion tries again shortly"
      case .unknownProfile(let profile, let server):
        return "no profile '\(profile)' for \(server) — create it in Bastion"
      case .notConfigured(let profile, let missing):
        return "profile '\(profile)' is missing \(missing.joined(separator: ", "))"
      case .startFailed(let detail):
        return "could not start the server: \(detail)"
      case .remoteRefused(let detail):
        return detail
      case .unreachable(let detail):
        return "could not start the server: \(detail)"
      case .appUnavailable(let detail):
        return detail
      case .circuitOpen(let profile, let until):
        let seconds = max(1, Int(until.timeIntervalSinceNow.rounded(.up)))
        return
          "\(profile) has failed to stay running and is not being restarted for another \(seconds)s"
      case .childDied(let detail):
        return "the server exited while handling this request (\(detail))"
      case .timedOut(let seconds):
        return "the server did not answer within \(seconds)s"
      case .malformedRequest(let detail):
        return "malformed JSON-RPC: \(detail)"
      }
    }
  }

  private let instances = OSAllocatedUnfairLock<[String: Instance]>(initialState: [:])
  /// Remote sessions, keyed the same way. A separate table rather than a
  /// protocol over both: the two share a method name and nothing else, and an
  /// abstraction that hid "this one has a pid and that one does not" would hide
  /// the single most important difference between them.
  private let remotes = OSAllocatedUnfairLock<[String: RemoteInstance]>(initialState: [:])
  /// One creation at a time per profile, and only per profile.
  ///
  /// Measured, on the first multi-client test: four concurrent first requests
  /// for `prod/shopify` spawned four children, three of which were immediately
  /// stopped as having lost the start race. It worked — every client got the
  /// right answer — but "works" is not the claim. The claim is one supervised
  /// instance per server, and four node processes and three SIGTERMs in the
  /// Activity window is that claim visibly failing.
  ///
  /// Per key rather than one global gate: a slow server starting must not hold
  /// up a different profile's first request.
  private let startGates = OSAllocatedUnfairLock<[String: DispatchSemaphore]>(initialState: [:])
  /// How many times each key has been stopped, so a start can tell whether a
  /// stop landed while it was spawning.
  ///
  /// `instanceFor` spawns and handshakes outside `instances`, which can take
  /// seconds. A `stop` in that window, from a profile edit turning writes off
  /// or a rotated credential, found nothing in the table to stop, and the child
  /// built from the old profile was inserted after it and served until its idle
  /// stop. Bumped before the removal in `stop`, and compared under the
  /// `instances` lock before an insert, always in that order of locks.
  private let generations = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])
  /// The backoff and the breaker, per profile, here rather than on `Instance`.
  /// A dead child's instance is replaced on the next request, and while the
  /// count lived on the instance it went back to zero every time — so a server
  /// that crashes on start was respawned on every request and the breaker
  /// never opened.
  private let backoff = RestartBackoff()

  /// Route one client request to the right child, starting it if needed.
  ///
  /// Synchronous and blocking, called from the connection's own dedicated
  /// thread. Everything below this line blocks — a handshake waits for a child
  /// to answer, a call waits for a response — and `onDedicatedThread` exists so
  /// that blocking costs a thread rather than a slot in a bounded pool. An
  /// async version of this ran first and was worse in the way that matters: the
  /// blocking still happened, it just happened on Swift's cooperative pool,
  /// where a handful of slow server startups can starve everything else in the
  /// process.
  /// `client` is the name the bearer token was issued to — authenticated, and
  /// the only identity here worth attributing anything to. The name a client
  /// reports in `clientInfo` is self-reported and, per the spec, explicitly not
  /// to be relied on; it is recorded beside this one, never instead of it.
  /// `progress` is the one piece of per-call state here, and it is per-CALL
  /// rather than per-client on purpose: it lives exactly as long as the request
  /// that asked for it. Defaulted, so the callers that ask nothing of it — and
  /// `ServerCheck` is one — do not mention it.
  func call(
    profile profileName: String, server serverID: String, frame: [String: Any], era: Dialect.Era,
    client: String, progress: ProgressSink? = nil
  ) throws -> Data? {
    // The user's installed list, never the catalog. Resolving through the
    // catalog here would spawn a server nobody asked for, which is the one
    // thing the old closed table was actually protecting against.
    guard let server = ServerStore.lookup(serverID) else {
      throw SupervisorError.unknownServer(serverID)
    }
    // Before the profile guard on purpose: a disabled server with no profile
    // should report the fact somebody can act on, not the incidental one.
    //
    // Note this is not a 404. It reaches the client as HTTP 200 carrying a
    // JSON-RPC error, the same way `unknownServer` already does, because a 500
    // or a 404 arrives in a client as "connection failed" — the least
    // informative possible rendering of a sentence that says exactly what to do.
    guard server.isEnabled else {
      throw SupervisorError.serverDisabled(serverID)
    }
    try Self.requireApproval(server)
    guard let profile = ProfileStore.lookup(name: profileName, server: serverID) else {
      throw SupervisorError.unknownProfile(profile: profileName, server: serverID)
    }

    // Dispatch on HOW this server is reached, which is the question being
    // asked. This used to test `origin == .builtin` — asking where a definition
    // came from in order to work out how to talk to it — and that conflation
    // had exactly one server to be wrong about until there were two kinds.
    switch server.transport {
    case .inProcess:
      // Bastion itself. There is no package to install, no child to spawn, and
      // none of the machinery below — no id remapping, no waiter, no restart —
      // has anything to be out of step with.
      return try BuiltinServer.handle(frame, era: era, profile: profile, client: client)

    case .remote:
      // Somebody else's server. Nothing is supervised, because nothing here is
      // running it; what Bastion still does is hold the credential, be the one
      // identity, and write the audit line.
      //
      // `progress` is not forwarded. A remote reply is buffered whole before it
      // is looked at, and that is not an accident to be optimised away:
      // `RemoteEndpoint.verify(connectedTo:)` refuses a rebinding answer in the
      // completion handler, which it can only do because no byte has been handed
      // back yet. Streaming that leg means moving the address check, which is a
      // change to an anti-rebinding rule rather than to plumbing.
      let instance = try remoteInstanceFor(profile: profile, server: server)
      return try instance.handle(frame, era: era, client: client)

    case .child, .system:
      // A system command is a child once started: one process, N clients, the
      // same backoff, breaker, idle stop and tool filter. Only `ServerLocator`
      // tells them apart, by what it hands back to launch.
      let instance = try instanceFor(profile: profile, server: server)
      return try instance.handle(frame, era: era, client: client, progress: progress)
    }
  }

  /// Stop everything. Called when the app quits.
  func stopAll() {
    let live = instances.withLock { taken -> [Instance] in
      let all = Array(taken.values)
      taken.removeAll()
      return all
    }
    // Signalled together and waited on here: the app is about to exit, and a
    // SIGKILL scheduled for later would never fire. A child that ignores
    // SIGTERM would otherwise outlive Bastion holding its credentials.
    let processes = live.compactMap { $0.stop(reason: "Bastion is quitting", escalate: false) }
    ChildTermination.terminateAll(processes, grace: 3)

    let remote = remotes.withLock { taken -> [RemoteInstance] in
      let all = Array(taken.values)
      taken.removeAll()
      return all
    }
    for instance in remote { instance.stop(reason: "Bastion is quitting") }
  }

  func stop(profile: String, server: String) {
    retire(profile: profile, server: server, escalate: true)
  }

  /// `stop`, then wait for the child to be gone, SIGKILLed if it outlasts
  /// `grace`.
  ///
  /// For a caller about to move the child's state directory, which a plain
  /// `stop` does not allow: it closes stdin and SIGTERMs, and the child may
  /// still be writing its tokens for a moment after. A remote instance has no
  /// process, so it is only stopped.
  func stopAndWait(profile: String, server: String, grace: TimeInterval = 3) {
    let process = retire(profile: profile, server: server, escalate: false)
    if let process { ChildTermination.terminateAll([process], grace: grace) }
  }

  /// `stop` and `stopAndWait`'s shared half: bump the generation, take both
  /// kinds of instance out of the table and stop them. Returns the child's
  /// process when `escalate` is false, for the caller that waits on it.
  @discardableResult
  private func retire(profile: String, server: String, escalate: Bool) -> Process? {
    let key = "\(profile)/\(server)"
    generations.withLock { $0[key, default: 0] += 1 }
    let instance = instances.withLock { $0.removeValue(forKey: key) }
    let process = instance?.stop(reason: "stopped by request", escalate: escalate)
    let remote = remotes.withLock { $0.removeValue(forKey: key) }
    remote?.stop(reason: "stopped by request")
    Task(priority: Activity.priority) { @MainActor in Activity.shared.stopped(id: key) }
    return process
  }

  /// What is running right now, for the Activity window.
  ///
  /// Alive only. A crashed child's instance stays in the table until the next
  /// request replaces it or the reaper takes it, and every reader asks this to
  /// mean "warm": the profile editor to avoid a spawn, `ServerCheck` for a pid
  /// and whether the check found it running, and `list_servers` for its count.
  var running: [(id: String, pid: Int32, clients: Int)] {
    instances.withLock {
      $0.values.filter(\.isAlive).map { ($0.key, $0.pid, $0.clientCount) }
    }
  }

  /// Requests handed to a child and not yet answered.
  ///
  /// The one number that says whether it is safe to replace this process. A
  /// running instance is not a reason to wait — Bastion keeps children alive
  /// for half an hour after the last call — but a request in flight is: the
  /// client is blocked on a response that a relaunch would turn into a dropped
  /// connection, which reads as Bastion breaking rather than as Bastion
  /// updating.
  var inFlightCount: Int {
    let children = instances.withLock { $0.values.reduce(0) { $0 + $1.pendingCount } }
    // Remote calls count too. They are the ones most likely to be slow — a real
    // API call over somebody else's network — so leaving them out would make
    // the number most wrong exactly when it matters.
    let remote = remotes.withLock { $0.values.reduce(0) { $0 + $1.pendingCount } }
    return children + remote
  }

  /// The remote counterpart to `instanceFor`, and deliberately much smaller.
  ///
  /// There is nothing to spawn, so there is no start race worth a per-key gate
  /// out here — what does need serialising is the upstream handshake, and
  /// `RemoteInstance` owns that itself. What survives is the missing-variable
  /// check, because a profile with no credential fails the same way whichever
  /// transport it is on, and saying so before a request leaves the machine is
  /// better than relaying a 401 back.
  /// Before anything is spawned or reached: what a custom server runs or
  /// reaches was chosen on another Mac until somebody here says yes.
  private static func requireApproval(_ server: BastionServer) throws {
    switch ServerApprovalStore.refusal(for: server) {
    case .waiting(let from): throw SupervisorError.awaitingApproval(server: server.id, from: from)
    case .unknown: throw SupervisorError.approvalsUnreadable(server.id)
    case nil: break
    }
  }

  private func remoteInstanceFor(profile: Profile, server: BastionServer) throws
    -> RemoteInstance
  {
    let key = profile.id
    if let existing = remotes.withLock({ $0[key] }) { return existing }

    let missing = ProfileEnvironment.missing(for: profile, server: server)
    guard missing.isEmpty else {
      throw SupervisorError.notConfigured(profile: profile.name, missing: missing)
    }

    let created = try RemoteInstance(profile: profile, server: server)
    // Last writer wins, and the loser is simply dropped: creating one opens no
    // process and no connection, so a lost race costs an object rather than an
    // orphaned child.
    return remotes.withLock { table in
      if let existing = table[key] { return existing }
      table[key] = created
      return created
    }
  }

  private func instanceFor(profile: Profile, server: BastionServer) throws -> Instance {
    let key = profile.id
    if let existing = instances.withLock({ $0[key] }), existing.isAlive { return existing }

    let missing = ProfileEnvironment.missing(for: profile, server: server)
    guard missing.isEmpty else {
      throw SupervisorError.notConfigured(profile: profile.name, missing: missing)
    }

    // One creation at a time for this profile. Two concurrent first requests is
    // the normal case, not a race to worry about later — an editor and a CLI
    // starting together do exactly this.
    let gate = startGates.withLock { table -> DispatchSemaphore in
      if let existing = table[key] { return existing }
      let created = DispatchSemaphore(value: 1)
      table[key] = created
      return created
    }
    gate.wait()
    defer { gate.signal() }

    // Re-check behind the gate. The request that was second in line arrives
    // here with the child already started, which is the whole point.
    if let existing = instances.withLock({ $0[key] }), existing.isAlive { return existing }

    // Spawned outside the instances lock. Starting a child means a fork, an
    // exec and a blocking handshake, and holding that lock across all three
    // would stall every OTHER profile's requests behind one slow startup.
    //
    // Which is also the window a `stop` can land in unseen; see `generations`.
    // A child started from a profile that has since changed is discarded and
    // started again from the stores, a bounded number of times.
    var profile = profile
    var server = server
    for _ in 0..<3 {
      let generation = generations.withLock { $0[key, default: 0] }
      let created = try Instance(profile: profile, server: server, backoff: backoff)
      let current = instances.withLock { table -> Bool in
        guard generations.withLock({ $0[key, default: 0] }) == generation else { return false }
        table[key] = created
        return true
      }
      if current { return created }

      created.stop(reason: "the profile changed while it was starting")
      guard let fresh = ProfileStore.lookup(name: profile.name, server: server.id),
        let freshServer = ServerStore.lookup(server.id)
      else {
        throw SupervisorError.unknownProfile(profile: profile.name, server: server.id)
      }
      guard freshServer.isEnabled else { throw SupervisorError.serverDisabled(server.id) }
      try Self.requireApproval(freshServer)
      let missing = ProfileEnvironment.missing(for: fresh, server: freshServer)
      guard missing.isEmpty else {
        throw SupervisorError.notConfigured(profile: fresh.name, missing: missing)
      }
      profile = fresh
      server = freshServer
    }
    throw SupervisorError.startFailed("its profile kept changing while it was starting")
  }
}

// MARK: - One child

nonisolated extension Supervisor {
  /// A single server process and everyone talking to it.
  final class Instance: @unchecked Sendable {
    let key: String
    private let profile: Profile
    private let server: BastionServer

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

    private let state = OSAllocatedUnfairLock<State>(initialState: State())
    private let backoff: RestartBackoff
    /// Every connection thread writes to the one stdin; see `FrameWriter`.
    private let stdinWriter = FrameWriter()

    private struct State {
      var process: Process?
      var stdin: FileHandle?
      /// How many times this instance has spawned a child. The second and every
      /// one after it is a restart, which is the distinction the reliability
      /// figures need and the only place in the supervisor that knows it —
      /// `Activity` works it out from a row that does not outlive the app.
      var spawns = 0
      /// Client requests waiting on the child, keyed by the id Bastion gave
      /// them — never the id the client used.
      var pending: [Int: Waiter] = [:]
      var nextID = 1
      /// The child's `initialize` result, taken once at spawn.
      var handshake: SendableJSON<[String: Any]>?
      var clients: Set<String> = []
      /// Set by `stop()`. A thread still holding this instance after it left
      /// the table must not spawn a child on it: nothing would reap that
      /// child, it would not be in the table, and it would run with the
      /// profile as it was before the edit that retired it.
      var retired = false
      var lastActivity = Date()
      /// The credential values this child was spawned with, so a line it
      /// prints to stderr can have them struck before it reaches the log.
      var secretValues: [String] = []
      /// Tool names this child has annotated as mutating, accumulated from the
      /// `tools/list` replies that have passed through.
      ///
      /// Per instance, and an instance is per profile — but the annotation is a
      /// fact about the SERVER, so it is learned whether or not writes are on.
      /// Only servers gated by tool name use it; the ones with an env gate never
      /// register a write tool in the first place.
      var annotatedWriteTools: Set<String> = []
      /// Every tool this child exposes, as it last described them, or nil for
      /// "not asked yet".
      ///
      /// The one upstream schema cache in the app, and it exists for exactly one
      /// caller: `ToolFacade` cannot search or describe a list it does not hold.
      /// `ServerCheck` says why nothing else caches one and the reasoning stands
      /// — a stored tool list becomes a confident claim about a process that has
      /// since moved on — so this is scoped to survive it: it lives on the
      /// instance, not on disk, and `childExited` clears it beside the handshake
      /// so a restarted child is never described by the dead one's tools.
      var toolCatalog: SendableJSON<[[String: Any]]>?
      /// The idle-and-expiry sweep.
      ///
      /// In here rather than beside it as a bare `var` because `stop()` is
      /// reached from three threads — the reaper's own queue via `sweep`, the
      /// main actor at quit, and Sparkle's relaunch delegate — and every other
      /// field on this class is already behind the lock.
      var reaper: DispatchSourceTimer?
    }

    /// Sendable because it crosses threads by design: the request's thread
    /// stores it under `state`, and the reader, the reaper or the exit watcher
    /// resumes it. The ids are JSON the client sent, so they travel as
    /// `SendableJSON`, and every `resume` only records a result and signals.
    private struct Waiter: Sendable {
      let clientID: SendableJSON<Any>?
      let deadline: Date
      /// The log row this call is recorded in, so the reply can be attached to
      /// it. Correlating through `pending` rather than through a second table:
      /// this is already the thing that knows which response answers which
      /// request, and a parallel map would be a second answer to that question.
      let logID: UUID?
      /// The token the CLIENT chose, and where a frame carrying it goes.
      ///
      /// Here rather than in a table of its own, for the reason `logID` gives
      /// above: `pending` already knows which frames belong to which request,
      /// and it is already emptied on reply, on expiry, on child death and on
      /// shutdown. A second map would be a second answer, with a fourth
      /// lifetime to get wrong.
      let progress: (clientToken: SendableJSON<Any>, sink: ProgressSink)?
      /// Which client sent it, so a `notifications/cancelled` can find its own
      /// request among every client's. Nil for Bastion's own requests.
      var client: String? = nil
      let resume: @Sendable (Result<Data, Error>) -> Void
    }

    /// The manifest variables this profile's server marks secret.
    ///
    /// The one set of argument names Bastion can be *certain* are credentials.
    /// A third-party server's own `token` parameter is unknowable from here,
    /// which is why `CallCapture` carries a conventional-names backstop too.
    private var secretKeys: Set<String> {
      Set(server.env.filter(\.isSecret).map(\.name))
    }

    /// How long a single call may take.
    ///
    /// Generous, because these are real API calls over the network and a report
    /// download is genuinely slow — but finite, because a continuation that is
    /// never resumed is a client that hangs forever with no error to show.
    private static let callTimeout: TimeInterval = 180

    /// Stop a child that nobody has used for this long.
    ///
    /// The whole point of one instance per server is that it is cheap to leave
    /// running; the point of stopping it anyway is that `mcp-buzzberg` drives a
    /// browser, and a browser left running all week is not cheap.
    private static let idleTimeout: TimeInterval = 30 * 60

    /// Serialises start-and-handshake.
    ///
    /// `ensureRunning` is check-then-act — is there a live child, and has it
    /// handshaken — and both halves are several syscalls long. Two connection
    /// threads arriving on a dead child would each see "no", each spawn, and the
    /// loser would be a `node` process holding this profile's credentials that
    /// nothing ever terminates. Its eventual exit then tore down the child that
    /// won, because `childExited` cleared `pending` for whichever process
    /// happened to die.
    ///
    /// A semaphore rather than a lock on `state`: the whole point is to hold it
    /// ACROSS the spawn and the handshake, and the handshake blocks on the
    /// reader thread, which takes `state`. Nothing on the reader's path takes
    /// this, and neither does `childExited`, so a child that dies mid-handshake
    /// resolves the waiter instead of deadlocking against the thread waiting
    /// for it.
    private let lifecycle = DispatchSemaphore(value: 1)

    /// Serialises the one-time catalog walk.
    ///
    /// Two clients calling `tools/list` at the same moment would otherwise both
    /// walk it, which is harmless but wasteful; the second thread waits here and
    /// finds it warm. It cannot deadlock: the walk blocks on the reader thread,
    /// and the reader never takes this.
    private let catalogGate = DispatchSemaphore(value: 1)

    /// A server that returns the same cursor forever is a hang, not a big list.
    private static let catalogPageLimit = 20

    var pendingCount: Int { state.withLock { $0.pending.count } }
    var pid: Int32 { state.withLock { $0.process?.processIdentifier ?? -1 } }
    var clientCount: Int { state.withLock { $0.clients.count } }
    var isAlive: Bool { state.withLock { $0.process?.isRunning ?? false } }

    init(profile: Profile, server: BastionServer, backoff: RestartBackoff) throws {
      self.key = profile.id
      self.profile = profile
      self.server = server
      self.backoff = backoff
      try ensureRunning()
      startReaper()
    }

    // MARK: Lifecycle

    private func start() throws {
      if let until = backoff.blockedUntil(key) {
        throw SupervisorError.circuitOpen(profile: key, until: until)
      }

      let binaries: ServerBinaries
      do {
        binaries = try ServerLocator.locate(server)
      } catch {
        throw SupervisorError.startFailed(error.localizedDescription)
      }

      let environment = ProfileEnvironment.build(for: profile, server: server)
      // What the child must never be allowed to print back. stderr is relayed
      // to the log verbatim, and a server that echoes its config on startup, or
      // an API error that quotes the token it was sent, would otherwise put a
      // credential into LogStore and, with auditing on, into the audit file.
      // Short values are left alone: striking every "1" out of a log is worse.
      let secrets = secretKeys
      state.withLock { taken in
        taken.secretValues =
          environment
          .filter { secrets.contains($0.key) && $0.value.count >= 8 }
          .map(\.value)
      }

      let process = Process()
      process.executableURL = binaries.executable
      process.arguments = binaries.arguments
      process.environment = environment
      // Not the app's working directory, which is `/` under LaunchServices.
      // At least one server (`mcp-boursobank`) resolves a default output
      // directory relative to `cwd`, so an unset cwd writes a profile's
      // statements into whatever directory the app happened to start in.
      process.currentDirectoryURL = ProfileEnvironment.directory(
        profile: profile.name, server: server.id)

      let toChild = Pipe()
      let fromChild = Pipe()
      let childErr = Pipe()
      process.standardInput = toChild
      process.standardOutput = fromChild
      process.standardError = childErr

      // The ends Bastion keeps. A child that inherited another profile's pipe
      // would hold it open past its owner's exit — a cross-profile leak in the
      // one process whose job is keeping profiles apart.
      for handle in [
        toChild.fileHandleForWriting, fromChild.fileHandleForReading,
        childErr.fileHandleForReading,
      ] {
        closeOnExec(handle.fileDescriptor)
      }

      do {
        try process.run()
      } catch {
        noteFailure()
        throw SupervisorError.startFailed(error.localizedDescription)
      }

      let spawns = state.withLock {
        $0.process = process
        $0.stdin = toChild.fileHandleForWriting
        $0.lastActivity = Date()
        $0.spawns += 1
        return $0.spawns
      }
      CallStats.shared.noteStarted(
        profile: profile.name, server: server.id, isRestart: spawns > 1)

      hostLog(
        key, .info,
        "started (pid \(process.processIdentifier))"
          + (binaries.isDevelopment ? " — development build" : ""))

      let id = key
      let pid = process.processIdentifier
      let profileName = profile.name
      let serverID = server.id
      let writes = profile.allowWrites
      Task(priority: Activity.priority) { @MainActor in
        Activity.shared.started(
          id: id, profile: profileName, server: serverID, pid: pid, allowWrites: writes)
      }

      readLoop(fromChild.fileHandleForReading.fileDescriptor)
      drainStderr(childErr.fileHandleForReading)
      watchExit(process)
    }

    /// Read newline-delimited JSON from the child until EOF.
    private func readLoop(_ fd: Int32) {
      onDedicatedThread("bastion.child.\(server.id)") { [weak self] in
        // Reads come back with no regard for line boundaries, so a frame that
        // straddles two chunks has to be reassembled — and a large tool result
        // is exactly the size that does. See `LineFramer`.
        var framer = LineFramer()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
          let n = buffer.withUnsafeMutableBufferPointer { read(fd, $0.baseAddress, $0.count) }
          if n < 0 {
            if errno == EINTR { continue }
            break
          }
          if n == 0 { break }
          for line in framer.feed(buffer[0..<n]) { self?.received(line) }
        }
      }
    }

    /// stderr is log output by construction: every one of these servers keeps
    /// stdout clear because stdout is the JSON-RPC channel.
    private func drainStderr(_ handle: FileHandle) {
      let origin = key
      onDedicatedThread("bastion.stderr") { [weak self] in
        // Redacted a line at a time, not a read at a time. A read ends wherever
        // the pipe happened to, and a credential split across two of them was
        // matched by neither half and reached the log, and the audit file,
        // whole.
        var framer = LineFramer(limit: 1 << 20)
        let log = { (line: Data) in
          var text = String(decoding: line, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
          for secret in self?.state.withLock({ $0.secretValues }) ?? [] {
            text = text.replacingOccurrences(of: secret, with: "[redacted]")
          }
          if !text.isEmpty { hostLog(origin, .info, text) }
        }
        while true {
          let data = handle.availableData
          if data.isEmpty { break }
          for line in framer.feed(data) { log(line) }
        }
        if let tail = framer.flush() { log(tail) }
      }
    }

    private func watchExit(_ process: Process) {
      onDedicatedThread("bastion.reap") { [weak self] in
        process.waitUntilExit()
        self?.childExited(status: process.terminationStatus, process: process)
      }
    }

    /// Everyone waiting is told. This is the "blast radius" half of the crash
    /// answer: with one process per client a crash was one client's problem and
    /// nobody had to say anything. Here it is several clients' problem, so it
    /// has to be said out loud, to each of them and in the Activity window.
    private func childExited(status: Int32, process: Process) {
      // `nil` means "this exit is not ours to act on". A process that is no
      // longer the instance's, while a different one is, is an orphan from a
      // lost start race: tearing state down for it would fail every in-flight
      // request of the child that is alive and serving. A nil `current.process`
      // is the ordinary teardown — `stop()` clears it before the SIGTERM — and
      // must still resolve its waiters.
      let outcome = state.withLock { current -> (waiters: [Waiter], wasLive: Bool)? in
        if let live = current.process, live !== process { return nil }
        // Live means nobody took it away first. `stop()` and a failed
        // handshake both clear `process` before signalling, so their exits
        // are not crashes — and with the backoff outliving the instance, an
        // edit that restarts a profile must not count against it.
        let wasLive = current.process === process
        let taken = Array(current.pending.values)
        current.pending.removeAll()
        current.process = nil
        current.stdin = nil
        current.handshake = nil
        current.toolCatalog = nil
        return (taken, wasLive)
      }
      guard let (waiters, wasLive) = outcome else {
        hostLog(
          key, .error,
          "an orphaned server process exited (exit \(status)) — the live one was left alone")
        return
      }
      let detail = "exit \(status)"
      hostLog(
        key, status == 0 ? .info : .error,
        "server exited (\(detail))"
          + (waiters.isEmpty ? "" : " — \(waiters.count) request(s) in flight were dropped"))
      if status != 0, wasLive { noteFailure() }
      CallStats.shared.noteExited(profile: profile.name, server: server.id)
      let id = key
      let dropped = waiters.count
      Task(priority: Activity.priority) { @MainActor in
        Activity.shared.exited(
          id: id,
          detail: detail + (dropped == 0 ? "" : " — \(dropped) request(s) dropped"))
      }
      for waiter in waiters { waiter.resume(.failure(SupervisorError.childDied(detail))) }
    }

    /// Exponential backoff with a ceiling, then a breaker.
    ///
    /// A server that cannot start — a revoked credential, a bad endpoint — will
    /// not start on the fourth try either, and retrying it on every request
    /// turns one misconfigured profile into a fork bomb. The breaker makes the
    /// failure legible instead: the error names the profile and says when it
    /// will be tried again.
    private func noteFailure() {
      backoff.failed(key)
    }

    private func noteSuccess() {
      backoff.succeeded(key)
      state.withLock { $0.lastActivity = Date() }
    }

    /// Retire this instance and stop its child.
    ///
    /// SIGTERM first: the child gets to close its own token file and flush its
    /// own state, and `childExited` still resolves every waiter. Then SIGKILL
    /// if it is still there after the grace — unless `escalate` is false, when
    /// the caller is collecting processes to wait on together and gets this
    /// one back.
    @discardableResult
    func stop(reason: String, escalate: Bool = true) -> Process? {
      let (timer, process, stdin) = state.withLock {
        current -> (DispatchSourceTimer?, Process?, FileHandle?) in
        current.retired = true
        let timer = current.reaper
        current.reaper = nil
        let taken = current.process
        current.process = nil
        let pipe = current.stdin
        current.stdin = nil
        return (timer, taken, pipe)
      }
      timer?.cancel()
      // EOF on stdin is the polite half of the signal: a stdio server's read
      // loop ends on it, and nothing else will ever write to this pipe.
      try? stdin?.close()
      guard let process, process.isRunning else { return nil }
      hostLog(key, .info, "stopping — \(reason)")
      if escalate {
        ChildTermination.terminate(process, grace: 5)
        return nil
      }
      return process
    }

    /// Sweep expired calls and stop an idle child.
    private func startReaper() {
      let timer = DispatchSource.makeTimerSource(
        queue: DispatchQueue(label: "io.mgcrea.bastion.reaper"))
      timer.schedule(deadline: .now() + 10, repeating: 10)
      timer.setEventHandler { [weak self] in self?.sweep() }
      timer.resume()
      state.withLock { $0.reaper = timer }
    }

    private func sweep() {
      let now = Date()
      let expired = state.withLock { current -> [Waiter] in
        let due = current.pending.filter { $0.value.deadline <= now }
        for id in due.keys { current.pending.removeValue(forKey: id) }
        return Array(due.values)
      }
      for waiter in expired {
        waiter.resume(.failure(SupervisorError.timedOut(seconds: Int(Self.callTimeout))))
      }

      let idle = state.withLock {
        $0.pending.isEmpty && now.timeIntervalSince($0.lastActivity) > Self.idleTimeout
      }
      if idle {
        Supervisor.shared.stop(profile: profile.name, server: server.id)
      }
    }

    // MARK: One request

    /// Handle one client frame, returning the response frame or `nil` for a
    /// notification.
    ///
    /// `era` decides what the client is owed. The child below is legacy either
    /// way — every server in the manifest is — so this is where the two eras
    /// stop being different.
    func handle(
      _ incoming: [String: Any], era: Dialect.Era, client: String, progress: ProgressSink? = nil
    ) throws -> Data? {
      var frame = incoming
      guard let method = frame["method"] as? String else {
        throw SupervisorError.malformedRequest("no method")
      }
      let clientID = frame["id"]
      let reported = Dialect.clientName(of: frame)

      if let reported {
        let announced = state.withLock { $0.clients.insert(reported).inserted }
        if announced { hostLog(key, .info, "client attached: \(client) (\(reported))") }
      }

      // Attribution happens for every frame, but only a request counts. A
      // notification is traffic, not a call, and counting it would inflate the
      // one number on the window somebody might quote.
      let id = key
      let counts = clientID != nil
      Task(priority: Activity.priority) { @MainActor in
        Activity.shared.called(id: id, client: client, reported: reported, counts: counts)
      }

      if case .modern = era {
        // `server/discover` is mandatory in the modern revision and no legacy
        // child implements one — asking mcp-shopify returns -32601, which is
        // exactly how the spec says to recognise a legacy server. Bastion
        // answers it from the handshake it already took at spawn.
        if method == "server/discover" {
          guard let clientID else {
            throw SupervisorError.malformedRequest("server/discover without id")
          }
          return try discoverReply(to: clientID)
        }
        // A modern frame naming a legacy method. Not forwarded: the child was
        // initialized once at spawn and a second `initialize` is a protocol
        // error to it, so the honest answer is that Bastion does not implement
        // this method on this era — which the gateway turns into the 404 the
        // spec asks for.
        if method == "initialize" || method == "notifications/initialized" {
          guard let clientID else { return nil }
          return try encode([
            "jsonrpc": "2.0", "id": clientID,
            "error": Dialect.methodNotFoundError(method),
          ])
        }
        // Strip the three namespaced keys the child has never heard of, and
        // nothing else — `_meta` is an open extension field in the legacy
        // revisions too, and it is where a progress token lives.
        frame = Dialect.stripModernMeta(from: frame)
      } else {
        // The legacy handshake never reaches the child. It happened once, at
        // spawn, and answering every client from that one result is precisely
        // what makes a shared instance possible: `initialize` is stateful, and
        // letting each client run its own would re-initialize a server other
        // clients are mid-conversation with.
        if method == "initialize" {
          guard let clientID else {
            throw SupervisorError.malformedRequest("initialize without id")
          }
          return try handshakeReply(to: clientID, from: frame)
        }
        // Same reason, in the other direction: a second `initialized` is a
        // protocol error to a server that has already had one.
        if method == "notifications/initialized" { return nil }
      }

      // The facade, for a profile that asked for it, and BEFORE the log row and
      // the write gate on purpose. `bastion_call_tool` is not intercepted, it is
      // REWRITTEN into the ordinary `tools/call` it stands for — so the audit
      // row, `CallCapture`'s secret-argument rules, the write gate below and the
      // frame the child receives all name the real tool, and not one of them has
      // to know the facade exists. That rewrite is the entire reason this belongs
      // in the gateway instead of in a facade server somebody installs beside it:
      // a bought one cannot unwrap what it is dispatching, so it turns a
      // supervised gateway into a bag of anonymous calls.
      //
      // Never for Bastion's own callers. The Chat pane budgets over the real list
      // and the deep check reports what the server exposes; both would otherwise
      // be told this server has three tools, and the check sheet would say so on
      // screen.
      //
      // And never for a client that defers schemas itself, whatever the profile
      // says — the `and` `ToolFacade.clientDefersSchemas` documents. That term
      // costs a set lookup on a string this line was already comparing: `client`
      // is the Keychain account the presented token was issued to, so the
      // gateway knows who is asking before it knows what they asked for. Three
      // conjuncts rather than one predicate, each naming its own reason.
      var facade = FacadeOutcome.passThrough
      if liveLazyTools, !ToolFacade.clientDefersSchemas(client),
        client != ServerCheck.client
      {
        facade = try facadeOutcome(for: frame, method: method, clientID: clientID)
        if case .rewritten(let rewritten) = facade { frame = rewritten }
      }

      let logID = LogStore.record(
        origin: key, frame: frame, mode: liveCapture, secretKeys: secretKeys)

      // Answered here, so the record has to be completed here too — `received`
      // is the only other place that attaches a reply and no reply is coming.
      if case .answered(let data) = facade {
        if let logID, let data,
          let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
          hostCallResult(
            logID, CallCapture.result(reply, mode: liveCapture, secretKeys: secretKeys),
            failed: CallCapture.isFailure(reply))
        }
        return data
      }

      // The write gate, for a child that has no environment variable to gate
      // with. Most do: they read `*_ALLOW_WRITES` at startup and never register
      // the tool, which is a stronger guarantee than this and is why `writeGate`
      // stays the preferred shape. But a server whose own read-only switch is a
      // CLI FLAG has neither — Bastion passes no argv — and the alternative was
      // to declare it `writeGate: null`, which `ToolProbe` reads as "every tool
      // is a read" and stops asking for confirmation over. So the gate moves to
      // the only thing Bastion controls: what it forwards.
      //
      // Identical to `RemoteInstance`, deliberately, and the rule itself is in
      // `WriteGate` so there is one of it rather than two.
      if !profile.allowWrites, !server.writeTools.isEmpty, method == "tools/call",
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

      // Make sure there is a child before rewriting anything into its numbering.
      try ensureRunning()

      guard let clientID else {
        // A notification. Forwarded and forgotten — there is nothing to
        // correlate and nothing to wait for. Except a cancel, which names a
        // request by the client's id and has to carry the child's.
        if method == "notifications/cancelled" {
          // Wrapped inside the lock, unwrapped outside it: an id is `Any`,
          // and the lock only hands back what is Sendable.
          let held = state.withLock { current in
            current.pending.map { (key: $0.key, client: $0.value.client, id: $0.value.clientID) }
          }
          let pending = held.map { (internalID: $0.key, client: $0.client, clientID: $0.id?.value) }
          guard let mapped = Dialect.cancelForChild(frame, from: client, pending: pending) else {
            hostLog(
              key, .info, "dropped a cancel from \(client): no single pending request matches it")
            return nil
          }
          try write(mapped)
          return nil
        }
        try write(frame)
        return nil
      }

      let data = try awaitReply(
        frame: frame, logID: logID, clientID: clientID, progress: progress, client: client)
      return filteredForWriteGate(data, method: method)
    }

    /// Send one frame under Bastion's own id and block until the child answers.
    ///
    /// Shared by client traffic and by the requests Bastion asks on its own
    /// behalf — `ensureCatalog`'s walk is the same wait as a client's call, and
    /// two copies of a hand-off this delicate is two places to get the
    /// exactly-once resume wrong.
    ///
    /// `clientID` and `logID` are carried rather than used: the reader attaches
    /// the reply to the right log row and answers under the id the CLIENT chose,
    /// and Bastion's own requests pass nil for both, which is what keeps them out
    /// of the Activity window. `progress` is carried the same way.
    private func awaitReply(
      frame: [String: Any], logID: UUID?, clientID: Any?, progress: ProgressSink? = nil,
      client: String? = nil
    ) throws -> Data {
      var frame = frame
      let internalID = state.withLock { current -> Int in
        let next = current.nextID
        current.nextID += 1
        return next
      }
      frame["id"] = internalID

      // The progress token gets the same treatment the id just got, for the
      // same reason: one pipe carries every client of this child, and two
      // clients are free to have picked token `1`. Sending both through
      // unremapped would route one project's progress into another's call.
      //
      // The token sent upstream IS the internal id, so `pending` is the token
      // table as well as the id table and there is no second numbering to keep
      // in step with the first. `received` reverses it.
      var carried: (clientToken: SendableJSON<Any>, sink: ProgressSink)?
      if let progress, let clientToken = Dialect.requestedProgressToken(in: frame) {
        carried = (SendableJSON(clientToken), progress)
        frame = Dialect.rewriting(
          progressToken: Dialect.mintedProgressToken(for: internalID, like: clientToken),
          in: frame, at: .requestMeta)
      }

      let outcome = OSAllocatedUnfairLock<Result<Data, Error>?>(initialState: nil)
      let semaphore = DispatchSemaphore(value: 0)
      let waiter = Waiter(
        clientID: clientID.map { SendableJSON($0) },
        deadline: Date().addingTimeInterval(Self.callTimeout),
        logID: logID,
        progress: carried,
        client: client
      ) { result in
        // Exactly once. Three different threads can reach a waiter — the reader
        // when a response arrives, the reaper when it expires, and the exit
        // watcher when the child dies — and removing it from `pending` is not
        // enough on its own, because one path can be holding a waiter it has
        // already taken while another is mid-flight.
        let first = outcome.withLock { current -> Bool in
          guard current == nil else { return false }
          current = result
          return true
        }
        if first { semaphore.signal() }
      }
      state.withLock { $0.pending[internalID] = waiter }

      do {
        try write(frame)
      } catch {
        _ = state.withLock { $0.pending.removeValue(forKey: internalID) }
        throw error
      }

      // No timeout here: the reaper owns the deadline, and a second timer would
      // be a second answer to the same question. Waiting forever is safe only
      // because every path that can strand this request — expiry, child death,
      // shutdown — resolves the waiter.
      semaphore.wait()
      guard let result = outcome.withLock({ $0 }) else {
        throw SupervisorError.childDied("no response")
      }
      return try result.get()
    }

    // MARK: - The write gate, for a child gated by tool name

    private var annotatedWriteTools: Set<String> {
      state.withLock { $0.annotatedWriteTools }
    }

    /// `WriteGate.gatesCall`, against this child's catalog — so a fresh
    /// instance refuses an annotated write tool on the first call rather than
    /// after the first `tools/list` a client happens to send.
    private func gatesCall(_ name: String) -> Bool {
      let (refused, learned) = WriteGate.gatesCall(
        name, declared: server.writeTools, annotated: annotatedWriteTools
      ) {
        try ensureRunning()
        return try ensureCatalog()
      }
      if !learned.isEmpty { state.withLock { $0.annotatedWriteTools.formUnion(learned) } }
      return refused
    }

    /// Hide the gated tools from `tools/list`, and learn the child's own
    /// annotations while passing them.
    ///
    /// Only `tools/list` is decoded. Every other reply is handed back as the
    /// bytes that arrived, because re-serialising somebody else's JSON to
    /// change nothing is a way to lose something — key order, a number's
    /// spelling — for no gain.
    private func filteredForWriteGate(_ data: Data, method: String) -> Data {
      // Only for a server the manifest gates by name. A child with an env gate
      // does not need it — with writes off it never registered the tool, so
      // there is nothing in the list to hide — and a child declared read-only
      // must not be filtered by annotation alone, or `ToolProbe` would promise
      // a tool that this then refuses.
      guard !server.writeTools.isEmpty, method == "tools/list",
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return data }

      let (response, learned) = WriteGate.filter(
        object, method: method, declared: server.writeTools, annotated: annotatedWriteTools,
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
      // The re-encode can only fail on something that came out of
      // `JSONSerialization` a moment ago, so the fallback is the original bytes
      // rather than an error: a filter that cannot run must not lose the reply.
      let filtered = (try? JSONSerialization.data(withJSONObject: response)) ?? data
      // Measured, not forecast. Everywhere else the saving from a write gate is
      // worked out from a stored listing; here it is the difference between two
      // buffers that both exist, which is the one figure on the statistics pane
      // nobody has to hedge.
      if filtered.count < data.count {
        CallStats.shared.noteSaved(
          profile: profile.name, server: server.id, gate: data.count - filtered.count)
      }
      return filtered
    }

    // MARK: - The facade

    private enum FacadeOutcome {
      /// Bastion answered it. Nil for a notification, which has no id to answer.
      case answered(Data?)
      /// `bastion_call_tool`, opened up into the call it stood for.
      case rewritten([String: Any])
      /// Not the facade's business.
      case passThrough
    }

    /// Every tool the child exposes, fetched once and held for its lifetime.
    ///
    /// Blocking, on the connection's own thread, which is what that thread is
    /// for: `handle` already waits on the child exactly this way for every
    /// client call. In the ordinary case it does no work at all, because
    /// `measureToolCost` warmed it off a reply it was taking anyway.
    ///
    /// The WHOLE list, following `nextCursor`. Under a facade a client can reach
    /// a tool only through `bastion_call_tool`, so a catalog missing page two is
    /// a set of tools that have silently ceased to exist — which is the one way
    /// this feature could lose something rather than just cost something.
    private func ensureCatalog() throws -> [[String: Any]] {
      if let held = state.withLock({ $0.toolCatalog })?.value { return held }
      catalogGate.wait()
      defer { catalogGate.signal() }
      // Again, inside the gate: the walk this thread queued behind may have been
      // the walk it was about to start.
      if let held = state.withLock({ $0.toolCatalog })?.value { return held }

      var collected: [[String: Any]] = []
      var cursor: String?
      var pages = 0
      repeat {
        var params: [String: Any] = [:]
        if let cursor { params["cursor"] = cursor }
        let frame: [String: Any] = ["jsonrpc": "2.0", "method": "tools/list", "params": params]
        let data = try awaitReply(frame: frame, logID: nil, clientID: nil)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let payload = object["result"] as? [String: Any],
          let entries = payload["tools"] as? [[String: Any]]
        else {
          throw SupervisorError.startFailed("the server would not list its tools")
        }
        collected += entries
        cursor = payload["nextCursor"] as? String
        pages += 1
      } while cursor != nil && pages < Self.catalogPageLimit

      if cursor != nil {
        hostLog(
          key, .error,
          "stopped listing tools after \(pages) pages — the server keeps asking for another")
      }
      let catalog = collected
      let frozen = SendableJSON(catalog)
      state.withLock { $0.toolCatalog = frozen }
      hostLog(key, .info, "catalog: \(catalog.count) tool(s) behind the facade")
      return catalog
    }

    /// The catalog as this profile is allowed to see it.
    ///
    /// The write gate has to run here as well as on `tools/call`, and for the
    /// reason `WriteGate.visibleTools` gives: a model never plans around a tool
    /// it cannot see, and a search that offers `update_app` to a profile that
    /// will then refuse it wastes a turn to teach nothing. Same guard as
    /// `filteredForWriteGate` — a child with an env gate never registered the
    /// tool, so there is nothing here to hide.
    private func facadeCatalog() throws -> [[String: Any]] {
      let catalog = try ensureCatalog()
      guard !server.writeTools.isEmpty else { return catalog }
      let learned = WriteGate.annotatedWriteTools(in: catalog)
      if !learned.isEmpty { state.withLock { $0.annotatedWriteTools.formUnion(learned) } }
      return WriteGate.visibleTools(
        in: catalog, declared: server.writeTools, annotated: annotatedWriteTools,
        allowWrites: profile.allowWrites)
    }

    /// `ToolFacade.route`, wired to this child.
    ///
    /// The fetch is behind `handles` so the catalog walk happens on the frames
    /// that need it and on no others — every `resources/read` and every ordinary
    /// `tools/call` from a client with a pre-toggle list goes straight past.
    private func facadeOutcome(for frame: [String: Any], method: String, clientID: Any?) throws
      -> FacadeOutcome
    {
      let params = frame["params"] as? [String: Any]
      guard ToolFacade.handles(method: method, params: params) else { return .passThrough }

      let catalog = try facadeCatalog()
      let writeTools = WriteGate.knownWriteTools(declared: server.writeTools, in: catalog)

      // The floor, and only on `tools/list`. A listing the declarations would
      // not meaningfully shrink is forwarded whole — see `ToolFacade`.
      //
      // ADVERTISING ONLY, deliberately asymmetric with the dispatch below. If a
      // client holds a fronted list from before this server grew a dispatcher of
      // its own, or from before its tool surface shrank, its next
      // `bastion_call_tool` still has to work; refusing it would break a live
      // session to buy nothing, which is the argument `route` already makes for
      // letting a real tool name pass through.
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
        return .passThrough
      }

      switch ToolFacade.route(
        method: method, params: params, catalog: catalog,
        writeTools: writeTools,
        displayName: server.displayName, summary: server.summary)
      {
      case .answer(let result):
        // A notification naming a facade tool has no id to answer under, and
        // there is nothing to forward either — the tool it names does not exist
        // below. Swallowed, which is what `nil` means everywhere else here.
        guard let clientID else { return .answered(nil) }
        let answer = try encode(["jsonrpc": "2.0", "id": clientID, "result": result])
        // Only on a listing, and only the part that is genuinely a saving: the
        // declarations still cost something, so what was kept out is the
        // catalogue minus what went in its place.
        if method == "tools/list" {
          let listed = ToolFacade.listingBytes(catalog)
          if listed > answer.count {
            CallStats.shared.noteSaved(
              profile: profile.name, server: server.id, facade: listed - answer.count)
          }
        }
        return .answered(answer)
      case .rewrite(let params):
        var rewritten = frame
        rewritten["params"] = params
        return .rewritten(rewritten)
      case .passThrough:
        return .passThrough
      }
    }

    /// Answer a legacy client's `initialize` from the child's, with the
    /// client's id.
    private func handshakeReply(to clientID: Any, from request: [String: Any]) throws -> Data {
      try ensureRunning()
      guard let result = state.withLock({ $0.handshake })?.value else {
        throw SupervisorError.startFailed("the server did not complete its handshake")
      }
      return try encode(["jsonrpc": "2.0", "id": clientID, "result": result])
    }

    /// Answer a modern client's `server/discover` from the same handshake.
    ///
    /// The child is started first if it is not running. Discovery is the one
    /// modern request that has to spawn something before it can be answered,
    /// because what it describes — capabilities, identity — is the child's, and
    /// only the child can say.
    private func discoverReply(to clientID: Any) throws -> Data {
      try ensureRunning()
      guard let handshake = state.withLock({ $0.handshake })?.value else {
        throw SupervisorError.startFailed("the server did not complete its handshake")
      }
      let result = Dialect.discoverResult(fromHandshake: handshake, serverID: server.id)
      hostLog(key, .info, "server/discover")
      return try encode(["jsonrpc": "2.0", "id": clientID, "result": result])
    }

    private func encode(_ frame: [String: Any]) throws -> Data {
      try JSONSerialization.data(withJSONObject: frame)
    }

    /// Both halves, because a running child that has not completed its
    /// handshake is not ready and looks exactly like one that is.
    ///
    /// `handshake` is cleared in `childExited` alongside the process, so a
    /// child that died and was restarted goes through this again rather than
    /// serving a cached capability list from a process that no longer exists.
    private func ensureRunning() throws {
      // Cheap path first, and deliberately outside the gate: a warm child is the
      // common case by a wide margin, and it costs one lock.
      if state.withLock({ $0.process?.isRunning == true && $0.handshake != nil }) { return }

      lifecycle.wait()
      defer { lifecycle.signal() }
      // Re-check under the gate. The thread that just released it may have done
      // exactly this work, in which case there is nothing left to do.
      if state.withLock({ $0.process?.isRunning == true && $0.handshake != nil }) { return }
      if state.withLock({ $0.retired }) {
        throw SupervisorError.childDied("this server was stopped")
      }
      let starting = state.withLock { $0.process?.isRunning != true }
      if starting { try start() }
      do {
        try performHandshake()
      } catch {
        // A child that never answered `initialize` is one nothing will use,
        // and when this is the first start nothing else knows it is there:
        // `Instance.init` throws, so the instance never reaches the table and
        // `stopAll` never sees it. Left alone it would run on, holding the
        // profile's credentials, one more per retry.
        noteFailure()
        if starting {
          let child = state.withLock { current -> Process? in
            let taken = current.process
            current.process = nil
            current.stdin = nil
            return taken
          }
          if let child {
            hostLog(key, .error, "stopping a server that did not complete its handshake")
            ChildTermination.terminate(child, grace: 2)
          }
        }
        throw error
      }
    }

    /// The one `initialize` the child ever sees.
    ///
    /// Synchronous and blocking on purpose: nothing may be routed to this child
    /// until it has answered, so there is no useful work to overlap with.
    private func performHandshake() throws {
      let id = state.withLock { current -> Int in
        let next = current.nextID
        current.nextID += 1
        return next
      }
      let request: [String: Any] = [
        "jsonrpc": "2.0", "id": id, "method": "initialize",
        "params": [
          // The dialect the CHILD speaks, from the manifest — not whatever a
          // client asked for. Translating between the two is `Dialect`'s job,
          // and conflating them here is how a server gets handed a protocol
          // version it has never heard of.
          "protocolVersion": server.dialect.rawValue,
          "capabilities": [:],
          "clientInfo": ["name": "bastion", "version": AppInfo.version],
        ],
      ]

      let semaphore = DispatchSemaphore(value: 0)
      let outcome = OSAllocatedUnfairLock<Result<Data, Error>?>(initialState: nil)
      // The handshake is Bastion's own request, not a client's, so there is no
      // log row for its reply to attach to and no client to report progress to.
      let waiter = Waiter(
        clientID: SendableJSON<Any>(id), deadline: Date().addingTimeInterval(30), logID: nil,
        progress: nil
      ) { result in
        outcome.withLock { current in
          guard current == nil else { return }
          current = result
        }
        semaphore.signal()
      }
      state.withLock { $0.pending[id] = waiter }
      do {
        try write(request)
      } catch {
        // Nothing will ever answer it, and a waiter left behind counts as a
        // request in flight until the reaper sweeps it.
        _ = state.withLock { $0.pending.removeValue(forKey: id) }
        throw error
      }

      guard semaphore.wait(timeout: .now() + 30) == .success else {
        _ = state.withLock { $0.pending.removeValue(forKey: id) }
        throw SupervisorError.startFailed("the server did not answer initialize within 30s")
      }
      guard let result = outcome.withLock({ $0 }) else {
        throw SupervisorError.startFailed("the server did not answer initialize")
      }
      let data = try result.get()
      guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let payload = frame["result"] as? [String: Any]
      else {
        throw SupervisorError.startFailed("the server's initialize reply was not a result")
      }

      let frozen = SendableJSON(payload)
      state.withLock { $0.handshake = frozen }
      try write([
        "jsonrpc": "2.0", "method": "notifications/initialized",
      ])
      noteSuccess()

      // The version the child actually agreed to, not the one it was asked
      // for. Worth a line: the manifest said 2025-06-18 for every server until
      // a live handshake showed they all negotiate 2025-11-25, and a pin that
      // silently costs a year of protocol is exactly the kind of thing that is
      // only ever noticed if something says it out loud.
      let negotiated = payload["protocolVersion"] as? String ?? "unknown"
      let asked = server.dialect.rawValue
      hostLog(
        key, negotiated == asked ? .info : .error,
        "handshake complete (protocol \(negotiated)"
          + (negotiated == asked ? "" : ", but the manifest says \(asked)") + ")")
      let instanceKey = key
      Task(priority: Activity.priority) { @MainActor in
        Activity.shared.negotiated(id: instanceKey, dialect: negotiated)
      }

      measureToolCost()
    }

    /// Ask once, for the figure the detail pane shows without being asked.
    ///
    /// Fire-and-forget, and that is the whole design: `performHandshake` is
    /// synchronous because nothing may be routed to a child before it answers,
    /// and hanging a second blocking round trip off the end would put a
    /// measurement in front of the first client request. This one is written
    /// and forgotten. A child that never answers, or answers with an error,
    /// leaves the stored figure exactly as it was.
    ///
    /// Once per process rather than per connect. The write gate is applied to a
    /// child at spawn, so this list cannot change under a running one, and
    /// `ProfileStore.upsert`, `ServerStore.upsert` and `ServerInstaller` all stop
    /// the child when anything that would move it changes.
    ///
    /// Bastion's own request, like the handshake above, so it takes no log row
    /// and no client id: this is not traffic anybody asked for, and the
    /// Activity window must not imply somebody did.
    private func measureToolCost() {
      let id = state.withLock { current -> Int in
        let next = current.nextID
        current.nextID += 1
        return next
      }
      let profileID = profile.id
      let allowWrites = profile.allowWrites
      let version = ServerInstaller.installedVersion(of: server)
      let declaredWrites = server.writeTools
      let waiter = Waiter(
        clientID: nil, deadline: Date().addingTimeInterval(30), logID: nil, progress: nil
      ) { [weak self] result in
        guard let data = try? result.get(),
          let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let payload = frame["result"] as? [String: Any],
          let entries = payload["tools"] as? [[String: Any]]
        else { return }
        // Warm the facade's catalog off the same reply, but only when the
        // server answered in one page. A truncated catalog is worse than none:
        // `ensureCatalog` would find it non-nil and stop, and `bastion_call_tool`
        // would then deny a tool that exists. The paged case falls through to
        // the full walk there, which is the right amount of work in the rare
        // case and none at all in the common one.
        if payload["nextCursor"] == nil {
          let frozen = SendableJSON(entries)
          self?.state.withLock { $0.toolCatalog = frozen }
        }
        // The gate learns from this listing too. It is the first one this
        // child answers, and without it a fresh instance knows no annotations
        // until a client happens to list.
        let learned = WriteGate.annotatedWriteTools(in: entries)
        if !learned.isEmpty {
          self?.state.withLock { $0.annotatedWriteTools.formUnion(learned) }
        }
        let bytes = ToolFacade.listingBytes(entries)
        // Both of `WriteGate`'s sources, so a view can later tell "no writes
        // here" from "Bastion cannot tell" — see `ToolCostStore.Measurement`.
        let writes = Set(declaredWrites).union(learned).count
        // Read here rather than inside the task: the task runs on the main
        // actor, and neither dictionary is Sendable, so neither may follow it.
        let count = entries.count
        let partial = payload["nextCursor"] != nil
        Task { @MainActor in
          ToolCostStore.shared.record(
            profileID: profileID, bytes: bytes, toolCount: count, partial: partial,
            version: version, allowWrites: allowWrites, writeToolCount: writes)
        }
      }
      state.withLock { $0.pending[id] = waiter }
      try? write(["jsonrpc": "2.0", "id": id, "method": "tools/list", "params": [:]])
    }

    // MARK: Wire

    private func write(_ frame: [String: Any]) throws {
      guard let stdin = state.withLock({ $0.stdin }) else {
        throw SupervisorError.childDied("stdin is closed")
      }
      var data = try JSONSerialization.data(withJSONObject: frame)
      data.append(UInt8(ascii: "\n"))
      guard stdinWriter.write(stdin.fileDescriptor, data) else {
        throw SupervisorError.childDied("could not write to the server")
      }
    }

    /// One frame from the child.
    private func received(_ line: Data) {
      guard var frame = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
        return
      }

      // A server→client REQUEST: it has both a method and an id. The old spec
      // used these for sampling, elicitation and roots; 2026-07-28 replaces
      // them with Multi Round-Trip Requests and they are on a ~12-month
      // offramp. Bastion refuses rather than routing: a shared instance has no
      // single client to ask, and picking one arbitrarily would hand one
      // project's agent a prompt raised on behalf of another's.
      if let method = frame["method"] as? String {
        if let id = frame["id"] {
          hostLog(key, .error, "server asked for '\(method)' — refused (not supported by Bastion)")
          let refusal: [String: Any] = [
            "jsonrpc": "2.0", "id": id,
            "error": [
              "code": -32601,
              "message":
                "Bastion does not relay server-initiated requests: one instance serves several clients, so there is no single client to ask.",
            ],
          ]
          try? write(refusal)
        }
        // A notification from the child with no id. Almost all of them have
        // nothing to correlate them to, so they are dropped rather than
        // broadcast — sending one client's `list_changed` to every client would
        // be worse than sending it to none.
        //
        // `notifications/progress` is the exception, and it is an exception of
        // kind rather than of degree: it carries a token, and the token names
        // exactly one in-flight request from exactly one client. That is the
        // whole difference. A frame whose token Bastion did not mint, or whose
        // request has already been answered, finds no waiter and falls through
        // to the same drop.
        if frame["id"] == nil, method == "notifications/progress",
          let token = Dialect.notifiedProgressToken(in: frame),
          let requestID = Dialect.internalID(fromProgressToken: token),
          // Read, never remove: progress does not complete a call.
          let carried = state.withLock({ $0.pending[requestID]?.progress })
        {
          let restored = Dialect.rewriting(
            progressToken: carried.clientToken.value, in: frame, at: .notificationParams)
          if let payload = try? JSONSerialization.data(withJSONObject: restored) {
            // Outside the lock, deliberately. This ends in a socket write, and
            // `state` is contended by every other thread in this class — a
            // syscall under it would serialise every client of this child
            // behind whichever one is slowest to read.
            carried.sink(payload)
          }
        }
        return
      }

      guard let internalID = frame["id"] as? Int else { return }
      let waiter = state.withLock { $0.pending.removeValue(forKey: internalID) }
      guard let waiter else { return }

      noteSuccess()

      // The reply, for a profile that opted into results. This is the only
      // place a child's response is ever inspected — the rest of this function
      // is id bookkeeping — so it is where the record is completed.
      if let logID = waiter.logID {
        hostCallResult(
          logID,
          CallCapture.result(frame, mode: liveCapture, secretKeys: secretKeys),
          failed: CallCapture.isFailure(frame))
      }

      // Hand the client back its own id. It has never seen Bastion's numbering
      // and must not start now: a client that saw an id it did not send would
      // treat the response as unsolicited and drop it.
      if let clientID = waiter.clientID {
        frame["id"] = clientID.value
      } else {
        frame.removeValue(forKey: "id")
      }
      guard let data = try? JSONSerialization.data(withJSONObject: frame) else {
        waiter.resume(.failure(SupervisorError.malformedRequest("unencodable response")))
        return
      }
      waiter.resume(.success(data))
    }
  }
}

extension LogStore {
  /// Record what a request reached for, and what it was called with.
  ///
  /// Method names, the name of whatever was asked for — a tool, a prompt, a
  /// resource URI — and, for a profile that records them, the arguments. Never
  /// a credential: `CallCapture` drops the tools whose argument *is* the
  /// secret and blanks anything under a secret-looking key, and it does that
  /// here rather than at each call site because a rule kept in one of three
  /// callers is a rule that holds a third of the time.
  ///
  /// Returns the id the reply should be attached to, or nil if this frame was
  /// not a call worth correlating. The caller keeps it across the wait.
  @discardableResult
  nonisolated static func record(
    origin: String, frame: [String: Any], mode: CallCapture.Mode = .off,
    secretKeys: Set<String> = []
  ) -> UUID? {
    guard let method = frame["method"] as? String else { return nil }
    let params = frame["params"] as? [String: Any]
    let identifier: String? =
      switch method {
      case "tools/call": params?["name"] as? String
      case "prompts/get": (params?["name"] as? String).map { "prompt: \($0)" }
      case "resources/read": (params?["uri"] as? String).map { "read: \($0)" }
      default: nil
      }
    guard let identifier else {
      hostLog(origin, .info, method)
      return nil
    }
    let arguments =
      method == "tools/call"
      ? CallCapture.arguments(
        tool: params?["name"] as? String, params: params, mode: mode, secretKeys: secretKeys)
      : nil
    return hostCall(origin, identifier, arguments: arguments)
  }
}

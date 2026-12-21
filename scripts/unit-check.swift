import Darwin
import Foundation
import Synchronization

/// Unit checks for the two files that had none and could have.
///
/// `Dialect` is the dual-era translation — the thing that makes "one handshake,
/// N clients" true — and `HTTP` is a hand-written parser sitting on a listening
/// socket. Both were covered only end to end, and end to end is where they are
/// hardest to cover: `make dialect` needs a running app *and* an installed
/// catalog server, so on a machine that has not installed one it does not run
/// at all, and `audit-listener.sh` only ever sends the parser well-formed
/// requests. Malformed input against a hand-rolled parser that runs *before*
/// authentication is exactly the case worth having.
///
/// A standalone `swiftc` binary, for the reason `wiring-check.swift` gives: the
/// Xcode project has no test target, and adding one means hand-editing
/// project.pbxproj — a bigger and riskier diff than the code under test. These
/// two files compile alone, so nothing had to be moved to make this possible.
///
/// Run with `make unit`.
@main
struct UnitCheck {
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

  // MARK: - Feeding the real parser real bytes

  /// Runs `HTTPRequest.read(from:)` against a socket carrying `raw`.
  ///
  /// A socketpair rather than a fixture, so the code under test is the code
  /// that runs in production — including the read loop, which is where the
  /// interesting failures are. Written from another thread because a header
  /// block deliberately larger than the socket buffer would otherwise deadlock
  /// the writer against a reader that has not started.
  ///
  /// `holdOpen` keeps the writer's end open for that long after the bytes are
  /// sent, which is how a stalled peer presents: not EOF, just silence.
  /// `trickle` sends one byte at a time with that pause between them — the
  /// slow-loris shape a per-read timeout never catches. `timeout` is passed
  /// straight through to the parser.
  static func parse(
    _ raw: String, holdOpen: TimeInterval = 0, trickle: TimeInterval = 0,
    timeout: TimeInterval? = nil
  ) -> HTTPRequest? {
    var fds: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return nil }
    let write = fds[1]
    let read = fds[0]
    let data = Data(raw.utf8)
    let writer = Thread {
      data.withUnsafeBytes { buffer in
        var sent = 0
        while sent < buffer.count {
          let step = trickle > 0 ? 1 : buffer.count - sent
          let n = Darwin.write(write, buffer.baseAddress!.advanced(by: sent), step)
          if n <= 0 { break }
          sent += n
          if trickle > 0 { Thread.sleep(forTimeInterval: trickle) }
        }
      }
      if holdOpen > 0 { Thread.sleep(forTimeInterval: holdOpen) }
      // EOF, so a read loop waiting on a declared length terminates instead of
      // hanging — which is also how a truncated request presents in the wild.
      close(write)
    }
    writer.start()
    defer { close(read) }
    return HTTPRequest.read(from: read, timeout: timeout)
  }

  /// Seconds a call took, beside its result.
  static func timed<T>(_ body: () -> T) -> (T, TimeInterval) {
    let started = DispatchTime.now()
    let value = body()
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
    return (value, elapsed)
  }

  static func request(_ headers: [String: String], method: String = "tools/call") -> HTTPRequest {
    HTTPRequest(method: "POST", path: "/s/p/s", headers: headers, body: Data())
  }

  static func main() {
    // A writer whose reader gave up early gets EPIPE, which by default is a
    // signal that kills the process. The gateway ignores it for the same reason.
    _ = signal(SIGPIPE, SIG_IGN)

    print("\nHTTP: a well-formed request")
    let ok = parse(
      "POST /s/prod/stripe?x=1 HTTP/1.1\r\nHost: 127.0.0.1:8720\r\nORIGIN: http://a\r\n"
        + "Content-Length: 7\r\n\r\n{\"a\":1}")
    check("the method is upper-cased", ok?.method == "POST")
    check("the path survives intact", ok?.path == "/s/prod/stripe?x=1")
    check("the body is exactly content-length", ok?.body == Data("{\"a\":1}".utf8))
    // A security check that missed a header because of capitalisation would
    // fail open, and clients genuinely disagree about case.
    check("headers are matched case-insensitively", ok?.header("origin") == "http://a")
    check("and the stored keys are lower-cased", ok?.headers["origin"] == "http://a")
    check("the query is not part of pathComponents", ok?.pathComponents == ["s", "prod", "stripe"])

    print("\nHTTP: malformed input, which nothing else exercises")
    check("no request line at all is refused", parse("") == nil)
    check("a one-word request line is refused", parse("GET\r\n\r\n") == nil)
    check("headers with no terminator are refused", parse("GET / HTTP/1.1\r\nHost: x\r\n") == nil)
    // The one place an unauthenticated peer controls an allocation: this runs
    // before the bearer token is looked at.
    check(
      "a header block over 64KB is refused rather than buffered",
      parse("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 70_000)) == nil)
    check(
      "a content-length over the cap is refused before the body is read",
      parse("POST / HTTP/1.1\r\nContent-Length: \(HTTPRequest.maxBody + 1)\r\n\r\n") == nil)
    // A short body is a truncated request, not a small one; serving it would
    // hand the supervisor half a JSON frame.
    check(
      "a body shorter than content-length is refused",
      parse("POST / HTTP/1.1\r\nContent-Length: 100\r\n\r\nshort") == nil)
    check(
      "a body longer than content-length is trimmed to it",
      parse("POST / HTTP/1.1\r\nContent-Length: 3\r\n\r\nabcdefgh")?.body == Data("abc".utf8))
    check(
      "a header line with no colon is skipped, not fatal",
      parse("GET / HTTP/1.1\r\ngarbage\r\nHost: x\r\n\r\n")?.header("host") == "x")
    check(
      "a non-numeric content-length reads as zero rather than throwing",
      parse("POST / HTTP/1.1\r\nContent-Length: abc\r\n\r\n")?.body.isEmpty == true)
    // Not a silly-input check. `Int("-1")` parses, so before the `>= 0` guard
    // this reached `body.prefix(-1)` and trapped — on the connection thread,
    // before any of the three refusals, taking the whole process down with it.
    check(
      "a negative content-length is refused rather than trapping the process",
      parse("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n") == nil)
    check(
      "a negative content-length is refused even with a body attached",
      parse("POST / HTTP/1.1\r\nContent-Length: -8\r\n\r\nabcdefgh") == nil)

    print("\nHTTP: the request deadline")
    // The parser used to block for as long as the peer stayed quiet, and it
    // runs before authentication, so a peer that sent half a header parked a
    // thread for free. A deadline on the whole request is the bound.
    let (whole, wholeTook) = timed {
      parse("GET / HTTP/1.1\r\nHost: x\r\n\r\n", timeout: 5)
    }
    check("a complete request is unaffected by a deadline", whole?.method == "GET")
    check("and returns at once", wholeTook < 1)
    let (halfHeader, halfTook) = timed {
      parse("GET / HTTP/1.1\r\nHost: x\r\n", holdOpen: 2, timeout: 0.2)
    }
    check("a half-sent header block times out", halfHeader == nil)
    check("in about the deadline, not the hold", halfTook < 1)
    let (shortBody, shortTook) = timed {
      parse("POST / HTTP/1.1\r\nContent-Length: 100\r\n\r\nshort", holdOpen: 2, timeout: 0.2)
    }
    check("a body that stops short of content-length times out", shortBody == nil)
    check("in about the deadline", shortTook < 1)
    // 28 bytes at 50 ms each is 1.4 s of traffic that never pauses for more
    // than 50 ms — under any per-read timeout, over a total one.
    let (trickled, trickleTook) = timed {
      parse("GET / HTTP/1.1\r\nHost: x\r\n\r\n", trickle: 0.05, timeout: 0.3)
    }
    check("a byte-at-a-time trickle times out on the total", trickled == nil)
    check("well before the bytes would have all arrived", trickleTook < 1)
    check(
      "and no deadline still waits for EOF",
      parse("GET / HTTP/1.1\r\nHost: x\r\n", holdOpen: 0.3) == nil)

    print("\nHTTP: the connection budget")
    let budget = ConnectionBudget(limit: 3)
    check("three slots can be taken", budget.acquire() && budget.acquire() && budget.acquire())
    check("the fourth is refused", !budget.acquire())
    check("and the count says so", budget.inFlight == 3)
    budget.release()
    check("a release makes room", budget.acquire())
    budget.release()
    budget.release()
    budget.release()
    check("releases balance to zero", budget.inFlight == 0)
    budget.release()
    check("and never below it", budget.inFlight == 0)
    let hammered = ConnectionBudget(limit: 8)
    let group = DispatchGroup()
    for _ in 0..<100 {
      group.enter()
      Thread {
        for _ in 0..<50 {
          if hammered.acquire() { hammered.release() }
        }
        group.leave()
      }.start()
    }
    group.wait()
    check("a hundred threads leave it balanced", hammered.inFlight == 0)

    print("\nHTTP: the loopback Host rule")
    check("127.0.0.1 with a port", HTTPRequest.isLoopbackHost("127.0.0.1:8720"))
    check("127.0.0.1 alone", HTTPRequest.isLoopbackHost("127.0.0.1"))
    check("localhost", HTTPRequest.isLoopbackHost("localhost"))
    check("LOCALHOST with a port, case-insensitively", HTTPRequest.isLoopbackHost("LOCALHOST:1"))
    // The listener is AF_INET; nothing can arrive over ::1, and a Host that
    // says so on an IPv4 connection is not a client Bastion wired.
    check("[::1] is refused", !HTTPRequest.isLoopbackHost("[::1]:8720"))
    check("::1 is refused", !HTTPRequest.isLoopbackHost("::1"))
    check("a foreign name is refused", !HTTPRequest.isLoopbackHost("evil.example"))
    check(
      "a loopback prefix on a foreign name is refused",
      !HTTPRequest.isLoopbackHost("127.0.0.1.evil.example"))
    check("an empty Host is refused", !HTTPRequest.isLoopbackHost(""))

    print("\nHTTP: the status lines a refusal needs")
    func statusLine(_ response: HTTPResponse) -> String {
      String(decoding: response.wireFormat, as: UTF8.self).components(separatedBy: "\r\n").first
        ?? ""
    }
    check(
      "408 carries a reason",
      statusLine(HTTPResponse(status: 408, message: "x")) == "HTTP/1.1 408 Request Timeout")
    check(
      "503 carries a reason",
      statusLine(HTTPResponse(status: 503, message: "x")) == "HTTP/1.1 503 Service Unavailable")
    let busy = String(
      decoding: HTTPResponse(status: 503, message: "x", headers: ["Retry-After": "1"]).wireFormat,
      as: UTF8.self)
    check("a cap refusal can say when to retry", busy.contains("\r\nRetry-After: 1\r\n"))

    print("\nHTTP: the bearer token")
    func bearer(_ value: String) -> String? {
      request(["authorization": value]).bearerToken
    }
    check("a normal header yields the token", bearer("Bearer abc123") == "abc123")
    check("the scheme is case-insensitive", bearer("bearer abc123") == "abc123")
    check("another scheme yields nothing", bearer("Basic abc123") == nil)
    check("a scheme with no token yields nothing", bearer("Bearer") == nil)
    check("no header at all yields nothing", request([:]).bearerToken == nil)
    // A token with spaces would otherwise be truncated at the first one, and
    // the failure would look like a wrong token rather than a parsing bug.
    check("only the first space splits", bearer("Bearer a b") == "a b")

    print("\nHTTP: what the client says it will accept")
    func accepts(_ value: String?) -> Bool {
      (value.map { request(["accept": $0]) } ?? request([:])).acceptsEventStream
    }
    check("the media type on its own", accepts("text/event-stream"))
    check(
      "alongside json, as every MCP client sends it", accepts("application/json, text/event-stream")
    )
    check("case-insensitively", accepts("TEXT/EVENT-STREAM"))
    check("with a q-value attached", accepts("text/event-stream;q=0.9"))
    check("with spaces around it", accepts("  application/json ,  text/event-stream  "))
    check("json alone does not", !accepts("application/json"))
    check("no header at all does not", !accepts(nil))
    // The asymmetry that decides this: answering JSON to a client that would
    // have read a stream is safe, the reverse breaks the call. curl sends */*
    // by default and someone piping this to jq should keep getting one object.
    check("a wildcard does not, though it would match anything", !accepts("*/*"))
    // A substring match would pass this, and a substring match is the bug.
    check("a longer type that merely starts the same does not", !accepts("text/event-streamx"))
    check("nor one it merely ends with", !accepts("application/text/event-stream"))

    print("\nHTTP: a streamed reply")
    /// Runs `body` against one end of a socketpair and returns what came out
    /// the other. The real fd path, for the reason `parse` uses one.
    func streamed(armed: Bool = true, _ body: (HTTPStream) -> Void) -> String {
      var fds: [Int32] = [0, 0]
      guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return "" }
      body(HTTPStream(fd: fds[1], armed: armed))
      close(fds[1])
      var out = Data()
      var chunk = [UInt8](repeating: 0, count: 4096)
      while true {
        let n = chunk.withUnsafeMutableBufferPointer {
          Darwin.read(fds[0], $0.baseAddress, $0.count)
        }
        if n <= 0 { break }
        out.append(contentsOf: chunk[0..<n])
      }
      close(fds[0])
      return String(decoding: out, as: UTF8.self)
    }

    let stream = streamed { $0.send(Data("{\"a\":1}".utf8)) }
    check("the head says event-stream", stream.contains("Content-Type: text/event-stream\r\n"))
    check("it is a 200", stream.hasPrefix("HTTP/1.1 200 OK\r\n"))
    // The body is delimited by the close, which is the framing this server
    // already uses. A length it cannot know would be worse than none.
    check("there is no content-length", !stream.lowercased().contains("content-length"))
    check("and no chunked encoding either", !stream.lowercased().contains("transfer-encoding"))
    check("it still closes", stream.contains("Connection: close\r\n"))
    check("nosniff survives", stream.contains("X-Content-Type-Options: nosniff\r\n"))
    check("no-store survives", stream.contains("Cache-Control: no-store\r\n"))
    // An `id:` is what invites a client back with Last-Event-ID, and there is
    // no session and no replay buffer behind it.
    check("no event carries an id", !stream.contains("\nid:"))
    check("the payload arrives as one data line", stream.hasSuffix("data: {\"a\":1}\n\n"))

    // A payload with newlines in it: one `data:` line each, which is what
    // ServerSentEvents.dataPayloads joins back together.
    let multi = streamed { $0.send(Data("{\n  \"a\": 1\n}".utf8)) }
    check(
      "a multi-line payload becomes several data lines",
      multi.hasSuffix("data: {\ndata:   \"a\": 1\ndata: }\n\n"))
    let bodyOnly = multi.components(separatedBy: "\r\n\r\n").dropFirst().joined(
      separator: "\r\n\r\n")
    check(
      "and round-trips through the reader",
      ServerSentEvents.dataPayloads(in: Data(bodyOnly.utf8)).first.map {
        String(decoding: $0, as: UTF8.self)
      } == "{\n  \"a\": 1\n}")

    // Two frames then the result, which is the whole shape of a streamed call.
    let full = streamed { out in
      out.send(Data("{\"m\":\"p\",\"n\":1}".utf8))
      out.send(Data("{\"m\":\"p\",\"n\":2}".utf8))
      out.finish(with: HTTPResponse(json: ["id": 7, "result": [:]]))
    }
    check(
      "progress frames precede the result",
      ServerSentEvents.dataPayloads(
        in: Data(full.components(separatedBy: "\r\n\r\n").dropFirst().joined().utf8)
      ).count == 3)

    // A progress frame the child sends late — after the call has its result —
    // must not follow the result onto the wire. `finish` wrote outside the
    // lock and set nothing, so a frame that arrived from the reader thread
    // went out behind it, and a client reading the result as the end of the
    // call then read another event.
    var lateRefused = true
    let late = streamed { out in
      out.send(Data("{\"m\":\"p\",\"n\":1}".utf8))
      out.finish(with: HTTPResponse(json: ["id": 7, "result": [:]]))
      lateRefused = !out.send(Data("{\"m\":\"p\",\"n\":2}".utf8))
    }
    let latePayloads = ServerSentEvents.dataPayloads(
      in: Data(late.components(separatedBy: "\r\n\r\n").dropFirst().joined().utf8))
    check("a frame after the result is refused", lateRefused)
    check(
      "so the result is the last event",
      latePayloads.last.map { String(decoding: $0, as: UTF8.self) }?.contains("\"result\"") == true)

    // Not armed: nothing is written and the caller falls back to a normal
    // buffered response, which is what keeps today's behaviour today's.
    let inert = HTTPStream(fd: -1, armed: false)
    check("an unarmed stream sends nothing", !inert.send(Data("{}".utf8)))
    check("and never reports itself open", !inert.isOpen)
    check(
      "so a finish on it writes nothing",
      {
        inert.finish(with: HTTPResponse(json: [:]))
        return !inert.isOpen
      }())

    // A dead socket must not leave the stream looking usable: a well-formed
    // event appended after a truncated one parses cleanly and says something
    // false.
    let dead = HTTPStream(fd: -1, armed: true)
    check("a send to a dead fd fails", !dead.send(Data("{}".utf8)))
    check("and every later send is refused", !dead.send(Data("{}".utf8)))

    print("\nHTTP: the JSON-RPC id, which an error is returned against")
    // An error carrying the wrong id is worse than no error: the client matches
    // it to nothing and waits out its own timeout on a request already failed.
    check("a numeric id is found", HTTPRequest.jsonRPCID(of: Data("{\"id\":7}".utf8)) as? Int == 7)
    check(
      "a string id is found",
      HTTPRequest.jsonRPCID(of: Data("{\"id\":\"x\"}".utf8)) as? String == "x")
    check("a notification has none", HTTPRequest.jsonRPCID(of: Data("{\"a\":1}".utf8)) == nil)
    check(
      "garbage yields none rather than throwing", HTTPRequest.jsonRPCID(of: Data("{{{".utf8)) == nil
    )

    print("\nHTTP: the response on the wire")
    let wire = String(decoding: HTTPResponse(status: 403, message: "no").wireFormat, as: UTF8.self)
    check("the status line carries a reason", wire.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
    check("every response closes the connection", wire.contains("Connection: close\r\n"))
    // Nothing here is meant for a browser, and the headers say so.
    check("nosniff is always set", wire.contains("X-Content-Type-Options: nosniff\r\n"))
    check("responses are never cached", wire.contains("Cache-Control: no-store\r\n"))
    check(
      "content-length matches the body",
      wire.contains("Content-Length: \(("{\"error\":\"no\"}").utf8.count)\r\n"))
    check(
      "extra headers are emitted",
      String(
        decoding: HTTPResponse(status: 401, message: "x", headers: ["WWW-Authenticate": "Bearer"])
          .wireFormat, as: UTF8.self
      ).contains("WWW-Authenticate: Bearer\r\n"))

    print("\nDialect: which era a frame is speaking")
    func era(_ frame: [String: Any]) -> Dialect.Era { Dialect.era(of: frame) }
    func isLegacy(_ e: Dialect.Era) -> Bool { if case .legacy = e { true } else { false } }
    func isModern(_ e: Dialect.Era) -> Bool { if case .modern = e { true } else { false } }
    func isUnsupported(_ e: Dialect.Era) -> Bool {
      if case .unsupported = e { true } else { false }
    }

    // The ambiguous case must resolve to the era that can still be served: a
    // legacy client has no fall-forward mechanism.
    check("no params at all is legacy", isLegacy(era(["method": "tools/list"])))
    check("params with no _meta is legacy", isLegacy(era(["params": ["a": 1]])))
    check(
      "a declared modern version is modern",
      isModern(
        era([
          "params": [Dialect.metaKey: [Dialect.versionKey: Dialect.latest.rawValue]]
        ])))
    check(
      "a version nobody speaks is unsupported, not legacy",
      isUnsupported(era(["params": [Dialect.metaKey: [Dialect.versionKey: "1999-01-01"]]])))

    print("\nDialect: the client's self-reported name")
    check(
      "a modern client is read from _meta",
      Dialect.clientName(of: [
        "params": [Dialect.metaKey: [Dialect.clientInfoKey: ["name": "modern"]]]
      ]) == "modern")
    check(
      "a legacy client is read from clientInfo",
      Dialect.clientName(of: ["params": ["clientInfo": ["name": "legacy"]]]) == "legacy")
    check("an anonymous frame yields nothing", Dialect.clientName(of: ["params": [:]]) == nil)

    print("\nDialect: stripping modern metadata for a legacy child")
    // Dropping the whole object would silently disable progress reporting on
    // every modern request — a bug that presents as "the new protocol feels
    // slower" rather than as a failure.
    let mixed: [String: Any] = [
      "method": "tools/call",
      "params": [
        "name": "t",
        Dialect.metaKey: [
          Dialect.versionKey: "2026-07-28",
          Dialect.clientInfoKey: ["name": "x"],
          Dialect.clientCapabilitiesKey: [:],
          "progressToken": 42,
        ],
      ],
    ]
    let stripped = Dialect.stripModernMeta(from: mixed)
    let strippedMeta = (stripped["params"] as? [String: Any])?[Dialect.metaKey] as? [String: Any]
    check("the version key is removed", strippedMeta?[Dialect.versionKey] == nil)
    check("the client info key is removed", strippedMeta?[Dialect.clientInfoKey] == nil)
    check("the capabilities key is removed", strippedMeta?[Dialect.clientCapabilitiesKey] == nil)
    check("a progress token survives", strippedMeta?["progressToken"] as? Int == 42)
    check(
      "other params are untouched",
      (stripped["params"] as? [String: Any])?["name"] as? String == "t")

    // A legacy server must never see an empty object where it expected none.
    let onlyModern: [String: Any] = [
      "params": ["a": 1, Dialect.metaKey: [Dialect.versionKey: "2026-07-28"]]
    ]
    let emptied = Dialect.stripModernMeta(from: onlyModern)
    check(
      "_meta is removed entirely when nothing else was in it",
      (emptied["params"] as? [String: Any])?[Dialect.metaKey] == nil)
    check(
      "a frame with no params is returned unchanged",
      Dialect.stripModernMeta(from: ["method": "x"])["method"] as? String == "x")

    print("\nDialect: progress tokens, and which field they live in")
    // A request carries the token inside _meta; a notification carries it at
    // the top level of params. One helper looking in both places would pass
    // every test and match the wrong field on real traffic.
    let asked: [String: Any] = [
      "method": "tools/call", "id": 1,
      "params": ["name": "x", "_meta": ["progressToken": 7]],
    ]
    let told: [String: Any] = [
      "method": "notifications/progress",
      "params": ["progressToken": 7, "progress": 30],
    ]
    check(
      "a request's token is read from _meta", Dialect.requestedProgressToken(in: asked) as? Int == 7
    )
    check(
      "and is not mistaken for a notification's", Dialect.notifiedProgressToken(in: asked) == nil)
    check(
      "a notification's token is read from params",
      Dialect.notifiedProgressToken(in: told) as? Int == 7)
    check("and is not mistaken for a request's", Dialect.requestedProgressToken(in: told) == nil)
    check(
      "a request that asked for nothing has none",
      Dialect.requestedProgressToken(in: ["params": ["name": "x"]]) == nil)
    check(
      "a frame with no params at all has none", Dialect.requestedProgressToken(in: ["id": 1]) == nil
    )
    // JSONSerialization turns a JSON null into NSNull, which is not a token.
    check(
      "an explicit null is not a token",
      Dialect.requestedProgressToken(in: ["params": ["_meta": ["progressToken": NSNull()]]]) == nil)

    // The token Bastion sends upstream IS the internal request id, so there is
    // no second numbering to keep in step with the first. The client's own type
    // survives the trip: a server that declared its token a string would choke
    // on an integer.
    check(
      "a numeric token mints a bare id",
      Dialect.mintedProgressToken(for: 42, like: 7) as? Int == 42)
    check(
      "a string token mints a prefixed one",
      Dialect.mintedProgressToken(for: 42, like: "abc") as? String == "bastion-42")
    check("a numeric mint reads back", Dialect.internalID(fromProgressToken: 42) == 42)
    check("a string mint reads back", Dialect.internalID(fromProgressToken: "bastion-42") == 42)
    // A child echoing its own unrelated token must not be routed anywhere.
    check("a foreign string token is not ours", Dialect.internalID(fromProgressToken: "42") == nil)
    check("nor a bare prefix", Dialect.internalID(fromProgressToken: "bastion-") == nil)
    check("nor a prefix with junk", Dialect.internalID(fromProgressToken: "bastion-x") == nil)
    check("nor an object", Dialect.internalID(fromProgressToken: ["a": 1]) == nil)

    // The round trip a streamed call actually performs.
    for client in [7 as Any, "abc" as Any] {
      let minted = Dialect.mintedProgressToken(for: 99, like: client)
      let outbound = Dialect.rewriting(progressToken: minted, in: asked, at: .requestMeta)
      let sameID =
        Dialect.internalID(
          fromProgressToken: Dialect.requestedProgressToken(in: outbound) ?? 0) == 99
      let restored = Dialect.rewriting(progressToken: client, in: told, at: .notificationParams)
      let back = Dialect.notifiedProgressToken(in: restored)
      let same =
        (back as? Int).map { $0 == client as? Int } ?? ((back as? String) == client as? String)
      check("a \(client) token survives the round trip", sameID && same == true)
    }
    check(
      "rewriting a request leaves the rest of it alone",
      (Dialect.rewriting(progressToken: 1, in: asked, at: .requestMeta)["params"]
        as? [String: Any])?["name"] as? String == "x")
    check(
      "rewriting a notification leaves the rest of it alone",
      (Dialect.rewriting(progressToken: 1, in: told, at: .notificationParams)["params"]
        as? [String: Any])?["progress"] as? Int == 30)

    print("\nDialect: the Base64 header sentinel")
    // Case-sensitive and lowercase, per the spec. Comparing case-insensitively
    // would let `=?BASE64?` through as a literal that happens to look like a
    // sentinel — the exact ambiguity the spec closes.
    check("a plain value passes through", Dialect.decodeHeaderValue("plain") == "plain")
    check(
      "a sentinel is decoded",
      Dialect.decodeHeaderValue("=?base64?" + Data("héllo".utf8).base64EncodedString() + "?=")
        == "héllo")
    check(
      "an upper-case marker is NOT a sentinel",
      Dialect.decodeHeaderValue("=?BASE64?aGk=?=") == "=?BASE64?aGk=?=")
    check(
      "invalid base64 inside a sentinel is refused",
      Dialect.decodeHeaderValue("=?base64?!!!?=") == nil)
    check(
      "an empty sentinel is not treated as one",
      Dialect.decodeHeaderValue("=?base64??=") == "=?base64??=")

    print("\nDialect: which methods must mirror a name")
    check(
      "tools/call mirrors params.name",
      Dialect.expectedName(for: ["method": "tools/call", "params": ["name": "t"]]) == "t")
    check(
      "resources/read mirrors params.uri",
      Dialect.expectedName(for: ["method": "resources/read", "params": ["uri": "u"]]) == "u")
    check(
      "tools/list mirrors nothing",
      Dialect.expectedName(for: ["method": "tools/list", "params": [:]]) == nil)

    print("\nDialect: header/body agreement")
    // Not tidiness. A load balancer routing on Mcp-Name while the server
    // executes params.name is a way to send one tool call through the policy
    // checks written for another — and Bastion is exactly such an intermediary.
    let version = Dialect.latest.rawValue
    let call: [String: Any] = ["id": 1, "method": "tools/call", "params": ["name": "refund"]]
    // A plain name is sent literally. Base64 is a SENTINEL form — `=?base64?…?=`
    // — not "always encode", and encoding without the markers produces a header
    // that compares as the literal base64 text and fails. Worth asserting both,
    // because getting this wrong looks exactly like a header-mismatch attack.
    check(
      "a literal Mcp-Name matching the body passes",
      Dialect.validateHeaders(
        request: request([
          "mcp-protocol-version": version, "mcp-method": "tools/call", "mcp-name": "refund",
        ]), frame: call, declaredVersion: version) == nil)
    check(
      "a Base64-sentinel Mcp-Name is decoded before comparing",
      Dialect.validateHeaders(
        request: request([
          "mcp-protocol-version": version, "mcp-method": "tools/call",
          "mcp-name": "=?base64?" + Data("refund".utf8).base64EncodedString() + "?=",
        ]), frame: call, declaredVersion: version) == nil)
    check(
      "base64 WITHOUT the sentinel markers is compared literally, and refused",
      Dialect.validateHeaders(
        request: request([
          "mcp-protocol-version": version, "mcp-method": "tools/call",
          "mcp-name": Data("refund".utf8).base64EncodedString(),
        ]), frame: call, declaredVersion: version) != nil)
    // The spec leaves notification headers undefined; inventing rules would
    // reject conforming clients.
    check(
      "a notification is exempt",
      Dialect.validateHeaders(
        request: request([:]), frame: ["method": "tools/call", "params": [:]],
        declaredVersion: version) == nil)
    check(
      "a missing version header is refused",
      Dialect.validateHeaders(
        request: request(["mcp-method": "tools/call"]), frame: call, declaredVersion: version)
        != nil)
    check(
      "a version header disagreeing with the body is refused",
      Dialect.validateHeaders(
        request: request(["mcp-protocol-version": "1999-01-01", "mcp-method": "tools/call"]),
        frame: call, declaredVersion: version) != nil)
    check(
      "a method header disagreeing with the body is refused",
      Dialect.validateHeaders(
        request: request(["mcp-protocol-version": version, "mcp-method": "tools/list"]),
        frame: call, declaredVersion: version) != nil)
    check(
      "a missing Mcp-Name on tools/call is refused",
      Dialect.validateHeaders(
        request: request(["mcp-protocol-version": version, "mcp-method": "tools/call"]),
        frame: call, declaredVersion: version) != nil)
    // The one that matters most: the header names a different tool than the
    // body executes.
    check(
      "an Mcp-Name naming a different tool is refused",
      Dialect.validateHeaders(
        request: request([
          "mcp-protocol-version": version, "mcp-method": "tools/call",
          "mcp-name": "read_only",
        ]), frame: call, declaredVersion: version) != nil)

    print("\nDialect: error shapes")
    check(
      "method-not-found uses the JSON-RPC code",
      Dialect.methodNotFoundError("x")["code"] as? Int == Dialect.methodNotFound)
    check(
      "a header mismatch has its own code",
      Dialect.headerMismatchError("x")["code"] as? Int == Dialect.headerMismatch)
    check(
      "an unsupported version has its own code, and names what was asked for",
      Dialect.unsupportedVersionError(requested: "1999-01-01")["code"] as? Int
        == Dialect.unsupportedVersion)

    print("\nWhich servers have a write path")
    // The rule six places used to spell out for themselves, each from
    // `writeGate != nil`. A remote server has no gate variable, so all six
    // decided Stripe was read-only: no toggle in the profile editor, a green
    // "read-only" badge, and — the one that mattered — the chat pane offering
    // a model every tool with no confirmation.
    func server(
      writeGate: String? = nil, writeTools: [String] = [],
      transport: BastionServer.Transport = .child(
        .init(
          npmName: "@a/b", binName: "b", distribution: .npm, localPath: "b", vendor: .mgcrea,
          provenance: false))
    ) -> BastionServer {
      BastionServer(
        id: "x", displayName: "X", summary: "", transport: transport, docsURL: nil,
        dialect: .v2025_11_25, writeGate: writeGate, writeTools: writeTools, gateBypass: [],
        authModes: [], stateEnv: [], callbackEnv: [], env: [])
    }
    let remote = BastionServer.Transport.remote(endpoint: URL(string: "https://mcp.example.com")!)

    check("a child with a gate has a write path", server(writeGate: "A_ALLOW_WRITES").hasWritePath)
    check("a child with no gate does not", !server().hasWritePath)
    check(
      "a remote server has one even with no writeTools",
      server(transport: remote).hasWritePath)
    check(
      "a remote server with writeTools has one",
      server(writeTools: ["w"], transport: remote).hasWritePath)
    check("Bastion's own server has one", server(writeGate: "BASTION_ALLOW_WRITES").hasWritePath)
    // The regression, named: this is what the profile editor asks before it
    // draws the toggle, and what the chat pane asks before it decides a tool
    // needs no confirmation.
    check(
      "the catalog's stripe entry has a write path",
      ServerCatalog.all.first { $0.id == "stripe" }?.hasWritePath == true)
    check(
      "and so does shopify, gated by SHOPIFY_ALLOW_WRITES since 0.7.0",
      ServerCatalog.all.first { $0.id == "shopify" }?.hasWritePath == true)
    check(
      "and context7, which really is read-only, does not",
      ServerCatalog.all.first { $0.id == "context7" }?.hasWritePath == false)

    print("\nWhat an edit to a custom server keeps")
    // `ServerStore.upsert` rebuilds the server from the definition, and the
    // per-install switch is not part of a definition.
    var before = server(transport: remote)
    before.isEnabled = false
    let after = server(transport: remote).carryingSwitches(from: before)
    check("a disabled server stays disabled", !after.isEnabled)

    print("\nWhich variables a profile fills in")
    // The gate is required to be in `env` — the manifest generator refuses a
    // `writeGate` that is not one of the declared variables, because a gate the
    // server never reads gates nothing. The profile editor drew that list
    // unfiltered, so every gated server offered a text field for the variable
    // its own toggle owns: typing in it was accepted, saved to profiles.json,
    // and then overwritten at spawn by `ProfileEnvironment.build`.
    func gated(_ gate: String?, _ names: [String]) -> BastionServer {
      BastionServer(
        id: "x", displayName: "X", summary: "",
        transport: .child(
          .init(
            npmName: "@a/b", binName: "b", distribution: .npm, localPath: "b", vendor: .mgcrea,
            provenance: false)),
        docsURL: nil, dialect: .v2025_11_25, writeGate: gate, writeTools: [], gateBypass: [],
        authModes: [], stateEnv: [], callbackEnv: [],
        env: names.map { .init(name: $0, isRequired: false, isSecret: false, summary: "") })
    }

    check(
      "the write gate is not one of them",
      gated("A_ALLOW_WRITES", ["A_HOST", "A_ALLOW_WRITES"]).editableEnv.map(\.name)
        == ["A_HOST"])
    check(
      "a server with no gate keeps every variable",
      gated(nil, ["A_HOST", "A_USER"]).editableEnv.count == 2)
    check(
      "a gate that is not in env removes nothing",
      gated("A_ALLOW_WRITES", ["A_HOST"]).editableEnv.map(\.name) == ["A_HOST"])

    // `list_profiles` returns a profile's stored values. A variable typed while
    // it was not secret keeps its plaintext there after the server marks it
    // secret, so the listing has to ask the server, not the file.
    let flipped = BastionServer(
      id: "x", displayName: "X", summary: "",
      transport: .child(
        .init(
          npmName: "@a/b", binName: "b", distribution: .npm, localPath: "b", vendor: .mgcrea,
          provenance: false)),
      docsURL: nil, dialect: .v2025_11_25, writeGate: nil, writeTools: [], gateBypass: [],
      authModes: [], stateEnv: [], callbackEnv: [],
      env: [
        .init(name: "A_HOST", isRequired: false, isSecret: false, summary: ""),
        .init(name: "A_TOKEN", isRequired: false, isSecret: true, summary: ""),
      ])
    let shown = flipped.shareableValues(["A_HOST": "h", "A_TOKEN": "plaintext"])
    check("a value the server now calls secret is not shared", shown["A_TOKEN"] == nil)
    check("and the rest are", shown == ["A_HOST": "h"])
    // Remote servers have no environment at all, so there is nothing for the
    // filter to be wrong about — but `hasWritePath` is true for them, and the
    // two properties are read side by side in the editor.
    check(
      "a remote server, which has a write path but no gate, keeps its variables",
      ServerCatalog.all.first { $0.id == "stripe" }.map { $0.editableEnv.count == $0.env.count }
        == true)
    // The catalog itself, so a new entry that spells its gate differently in
    // `writeGate` and in `env` is caught here rather than in the UI.
    for entry in ServerCatalog.all where entry.writeGate != nil {
      check(
        "\(entry.id) does not offer \(entry.writeGate!) as a field",
        !entry.editableEnv.contains { $0.name == entry.writeGate })
      check(
        "\(entry.id) drops exactly one variable",
        entry.editableEnv.count == entry.env.count - 1)
    }

    print("\nWhich way each write gate points")
    // The value a profile's toggle actually sends. Ours all point the same way
    // and always have; nobody else's do, and the failure is silent in the worst
    // direction — a server spawned with writes ON while the profile, the editor
    // and the Activity window all read as off.
    func polarised(_ sense: Bool) -> BastionServer {
      var s = gated("A_ALLOW_WRITES", ["A_ALLOW_WRITES"])
      s.writeGateEnablesWrites = sense
      return s
    }
    check(
      "a normal gate is \"1\" for writes on", polarised(true).gateValue(allowWrites: true) == "1")
    check("and \"0\" for writes off", polarised(true).gateValue(allowWrites: false) == "0")
    check(
      "an inverted gate is \"0\" for writes on",
      polarised(false).gateValue(allowWrites: true) == "0")
    check(
      "and \"1\" for writes off", polarised(false).gateValue(allowWrites: false) == "1")
    // No gate means nothing to set, whichever way the flag happens to sit —
    // `ProfileEnvironment.build` writes the variable only when both are present.
    check("no gate sets nothing", gated(nil, ["A"]).gateValue(allowWrites: true) == nil)
    check(
      "and a remote server sets nothing either",
      ServerCatalog.all.first { $0.id == "stripe" }?.gateValue(allowWrites: true) == nil)
    // Named, not counted. A count would let the next inverted gate in silently;
    // this makes it fail until somebody has read the server's source and said
    // so out loud. `ALLOW_ONLY_NON_DESTRUCTIVE_TOOLS` is why no name heuristic
    // can replace this list — it contains the word ALLOW and is inverted.
    let inverted: Set<String> = [
      "MDB_MCP_READ_ONLY", "READONLY", "ALLOW_ONLY_READONLY_TOOLS",
    ]
    check(
      "every gate not named as inverted enables writes",
      ServerCatalog.all
        .filter { $0.writeGate != nil && !inverted.contains($0.writeGate!) }
        .allSatisfy { $0.writeGateEnablesWrites })
    check(
      "and every one named as inverted really is",
      ServerCatalog.all
        .filter { $0.writeGate.map(inverted.contains) == true }
        .allSatisfy { !$0.writeGateEnablesWrites })

    print("\nWho publishes each catalog package")
    // The naming rule, asserted against what the generator wrote rather than
    // against the generator. A `.mgcrea` entry claims to be ours, so it is held
    // to the derivation; a `.thirdParty` entry claims the opposite, and the
    // things that cannot be checked offline for somebody else's package are
    // made unrepresentable instead.
    let children = ServerCatalog.all.compactMap { s in s.package.map { (s, $0) } }
    check(
      "every mgcrea package is @mgcrea/mcp-<id>",
      children.filter { $0.1.vendor == .mgcrea }
        .allSatisfy { $0.1.npmName == "@mgcrea/mcp-\($0.0.id)" })
    check(
      "no third-party entry claims our scope",
      children.filter { $0.1.vendor == .thirdParty }
        .allSatisfy { !$0.1.npmName.hasPrefix("@mgcrea/") })
    // `local` resolves only against a checkout named by dev.json, which nobody
    // has for a stranger's package — the install button would report "not
    // published" forever.
    check(
      "every third-party entry is published",
      children.filter { $0.1.vendor == .thirdParty }.allSatisfy { $0.1.distribution == .npm })
    // `boolean.default` is a claim about the server's own schema, and there is
    // no schema to read for a built bundle. Unrepresentable beats unverified.
    check(
      "no third-party entry declares a boolean",
      children.filter { $0.1.vendor == .thirdParty }
        .allSatisfy { $0.0.env.allSatisfy { $0.booleanDefault == nil } })
    // A custom server is the user's, and the scope is the only evidence there
    // is — unlike a manifest entry, where a stated vendor is what catches a
    // misspelled scope.
    check(
      "a custom @mgcrea package is still ours",
      BastionServer.Vendor.inferred(fromPackage: "@mgcrea/mcp-shopify") == .mgcrea)
    check(
      "and a lookalike scope is not",
      BastionServer.Vendor.inferred(fromPackage: "@mgcrea-ai/mcp-shopify") == .thirdParty)
    check(
      "and an unscoped package is not",
      BastionServer.Vendor.inferred(fromPackage: "mongodb-mcp-server") == .thirdParty)

    print("\nBuild provenance, as the catalog claims it")
    // These assert the manifest is COHERENT, not that npm still agrees — that
    // question needs the network and belongs to `make provenance-check`, which
    // is deliberately not in CI so that somebody else's release cannot turn an
    // unrelated pull request red. What is checked here is the part that must
    // hold with no network at all: that the claim is only ever made where it
    // could be true.
    //
    // Only a published package has a tarball for npm to have attested. A
    // `local` entry resolves against a checkout, and a remote entry installs
    // nothing at all, so neither can carry the claim.
    check(
      "only a published package claims provenance",
      children.allSatisfy { $0.1.distribution == .npm || !$0.1.provenance })
    // A regression guard on the emitter rather than on the manifest. The flag
    // has to be stated per entry, so a bug that wrote `false` everywhere would
    // leave every file consistent and every other check green — and a catalog
    // that silently stops claiming what it can prove is still a catalog saying
    // something untrue.
    let attested = children.filter { $0.1.provenance }
    check(
      "the catalog still claims provenance for somebody",
      !attested.isEmpty)
    // The claim is "built from the repo this entry links to", so an entry that
    // makes it must link a repo for `make provenance-check` to check against.
    // Without this, a `docsUrl` edited to null would turn a checkable claim into
    // an unfalsifiable one and nothing offline would notice.
    check(
      "and every entry that claims it links a GitHub repo to check against",
      attested.allSatisfy { $0.0.docsURL?.host() == "github.com" })

    print("\nA child gated by tool name rather than by a variable")
    // The shape that exists because Bastion passes no argv: a server whose own
    // read-only switch is a CLI flag has no variable to set, and writing it down
    // as `writeGate: nil` would tell ToolProbe every tool is a read.
    let toolGated = ServerCatalog.all.filter { $0.package != nil && !$0.writeTools.isEmpty }
    check("some catalog child is gated this way", !toolGated.isEmpty)
    check(
      "and every one of them has a write path",
      toolGated.allSatisfy { $0.hasWritePath })
    // One wire, one switch. An env gate is the stronger mechanism — the server
    // never registers the tool — so a server with both would be two answers to
    // the same question, drifting apart the first time one is edited.
    check(
      "no child carries both a gate variable and a tool list",
      ServerCatalog.all.allSatisfy {
        $0.package == nil || $0.writeGate == nil
          || $0.writeTools.isEmpty
      })
    check(
      "a tool-gated child sets no variable at spawn",
      toolGated.allSatisfy { $0.gateValue(allowWrites: true) == nil })
    // The regression this pairs with, from the section above: `hasWritePath`
    // was `writeGate != nil || isRemote`, which called every one of these
    // read-only and handed a model `browser_click` and `execute_sql` with no
    // confirmation at all.
    check(
      "playwright is not read-only",
      ServerCatalog.all.first { $0.id == "playwright" }?.hasWritePath == true)
    check(
      "and supabase is not either",
      ServerCatalog.all.first { $0.id == "supabase" }?.hasWritePath == true)

    print("\nHow a boolean variable's stored value is read")
    // This has to agree with the servers exactly, or the editor shows a switch
    // in one position while the server reads the other. Every repo that has a
    // `parseBool` spells it `["1", "true", "yes", "on"]` — appstore-connect,
    // keycloak, npm, ovh, reddit, unifi-network, unifi-protect and x — and
    // Cupertino's `packages/core` agrees.
    func parsed(_ raw: String) -> Bool? { BastionServer.EnvVar.parseBool(raw) }

    check("1 is true", parsed("1") == true)
    check("true is true", parsed("true") == true)
    check("yes is true", parsed("yes") == true)
    check("on is true", parsed("on") == true)
    check("case is ignored", parsed("TRUE") == true && parsed("On") == true)
    check("surrounding space is ignored", parsed("  1  ") == true)
    // The half that makes free text a trap, and the reason these are typed at
    // all: none of these is in the allowlist, so every one reads as FALSE.
    check("0 is false", parsed("0") == false)
    check("false is false", parsed("false") == false)
    check("y is false, not true", parsed("y") == false)
    check("enable is false, not true", parsed("enable") == false)
    check("yeah is false, not true", parsed("yeah") == false)
    // The third state. Not false — the server falls through to its own config
    // file and then to the manifest's stated default.
    check("unset is neither", parsed("") == nil)
    check("whitespace alone is unset", parsed("   ") == nil)

    print("\nWhich catalog variables are switches")
    let booleans = ServerCatalog.all.flatMap { server in
      server.env.filter { $0.booleanDefault != nil }.map { (server.id, $0) }
    }
    check("seven of them are typed", booleans.count == 7)
    // The ones that are not false, and the reason the control has three
    // positions: a two-way toggle would have to start somewhere, and starting
    // it off writes "0" over a default of true — silently ending certificate
    // verification on a camera console, or stopping the browser an OTP flow
    // has to open. Named rather than counted, so a new on-by-default switch
    // fails here until somebody has looked at it and said so.
    let onByDefault: Set<String> = ["UNIFI_PROTECT_VERIFY_TLS", "NPM_AUTO_OPEN_BROWSER"]
    check(
      "UNIFI_PROTECT_VERIFY_TLS defaults to on",
      booleans.first { $0.1.name == "UNIFI_PROTECT_VERIFY_TLS" }?.1.booleanDefault == true)
    check(
      "NPM_AUTO_OPEN_BROWSER defaults to on",
      booleans.first { $0.1.name == "NPM_AUTO_OPEN_BROWSER" }?.1.booleanDefault == true)
    check(
      "and every other one defaults to off",
      booleans.filter { !onByDefault.contains($0.1.name) }
        .allSatisfy { $0.1.booleanDefault == false })
    // The combinations the generator refuses, asserted against what it wrote.
    check("none is secret", booleans.allSatisfy { !$0.1.isSecret })
    check("none is required", booleans.allSatisfy { !$0.1.isRequired })
    check("none is a header sink", booleans.allSatisfy { $0.1.header == nil })
    check(
      "and none is a write gate",
      booleans.allSatisfy { pair in
        ServerCatalog.all.first { $0.id == pair.0 }?.writeGate != pair.1.name
      })
    // A switch is still an ordinary variable a profile fills in — unlike the
    // gate, which the toggle owns. Nothing should have removed these.
    check(
      "and every one is still offered in the editor",
      booleans.allSatisfy { pair in
        ServerCatalog.all.first { $0.id == pair.0 }?.editableEnv
          .contains { $0.name == pair.1.name } == true
      })

    // MARK: - Call capture
    //
    // The two things this file exists to stop, both of which are silent when
    // they go wrong: a credential reaching the log, and an unbounded payload
    // reaching a 2000-entry ring buffer.

    print("\nCall capture: what is never recorded")

    let secretKeys: Set<String> = ["SHOPIFY_TOKEN"]
    func params(_ tool: String, _ args: [String: Any]) -> [String: Any] {
      ["name": tool, "arguments": args]
    }

    // The headline. `set_credential`'s `value` is documented to models as
    // "never written to disk", and recording it would make that false.
    check(
      "set_credential's arguments are never captured",
      CallCapture.arguments(
        tool: "set_credential",
        params: params("set_credential", ["profile": "prod", "value": "s3cr3t-canary"]),
        mode: .argumentsAndResults, secretKeys: secretKeys) == nil)
    check(
      "and not at .arguments either",
      CallCapture.arguments(
        tool: "set_credential", params: params("set_credential", ["value": "s3cr3t-canary"]),
        mode: .arguments) == nil)

    let manifest = CallCapture.arguments(
      tool: "shopify_get_order",
      params: params("shopify_get_order", ["SHOPIFY_TOKEN": "s3cr3t-canary", "id": "992"]),
      mode: .arguments, secretKeys: secretKeys)
    check("a manifest secret is redacted", manifest?.contains("s3cr3t-canary") == false)
    check("and the rest of the call survives", manifest?.contains("992") == true)

    let nested = CallCapture.arguments(
      tool: "t",
      params: params("t", ["outer": ["inner": ["api_key": "s3cr3t-canary"]]]),
      mode: .arguments)
    check("a secret nested two levels down is redacted", nested?.contains("s3cr3t-canary") == false)

    let inArray = CallCapture.arguments(
      tool: "t", params: params("t", ["rows": [["password": "s3cr3t-canary"]]]), mode: .arguments)
    check("and one inside an array", inArray?.contains("s3cr3t-canary") == false)

    check("Api-Key matches api_key", CallCapture.isSecretKey("Api-Key", []))
    check("apiKey does too", CallCapture.isSecretKey("apiKey", []))
    check("orderId does not", !CallCapture.isSecretKey("orderId", []))

    print("\nCall capture: what each mode records")

    check(
      "off records no arguments",
      CallCapture.arguments(tool: "t", params: params("t", ["a": 1]), mode: .off) == nil)
    check(
      "arguments records arguments",
      CallCapture.arguments(tool: "t", params: params("t", ["a": 1]), mode: .arguments) != nil)
    check(
      "arguments records no result",
      CallCapture.result(["result": ["ok": true]], mode: .arguments) == nil)
    check(
      "argumentsAndResults records one",
      CallCapture.result(["result": ["ok": true]], mode: .argumentsAndResults) != nil)
    check(
      "an error frame is kept",
      CallCapture.result(["error": ["message": "no"]], mode: .argumentsAndResults) != nil)
    check("an error frame is a failure", CallCapture.isFailure(["error": ["message": "no"]]))
    check(
      "an isError result is a failure",
      CallCapture.isFailure(["result": ["isError": true]]))
    check("a plain result is not", !CallCapture.isFailure(["result": ["ok": true]]))

    print("\nCall capture: a failure read off raw bytes")

    // The legacy branch of the gateway hands a child's reply on without
    // decoding it, so the usage rollup judges failure from the bytes. The trap
    // is the casing: a protocol fault names "error" and a refused tool names
    // "isError", and `isError` contains no lowercase `error`. Scanning for the
    // first alone read every refused tool call as a success.
    func bytes(_ json: String) -> Data { Data(json.utf8) }
    check(
      "a JSON-RPC error frame reads as a failure",
      CallCapture.reportsFailure(
        bytes(#"{"jsonrpc":"2.0","id":1,"error":{"code":-32603,"message":"no"}}"#)))
    check(
      "and so does a refused tool, whose key is capitalised",
      CallCapture.reportsFailure(
        bytes(#"{"jsonrpc":"2.0","id":1,"result":{"content":[],"isError":true}}"#)))
    check(
      "a plain result does not",
      !CallCapture.reportsFailure(
        bytes(#"{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"ok"}]}}"#)))
    // `isError: false` is a success that names the key, which is the case the
    // cheap scan cannot answer alone — so it has to buy the parse and be right.
    check(
      "an explicit isError:false is a success",
      !CallCapture.reportsFailure(
        bytes(#"{"jsonrpc":"2.0","id":1,"result":{"content":[],"isError":false}}"#)))
    // A result whose own TEXT says "error" must not be read as one. This is why
    // the scan is a pre-filter and not the answer.
    check(
      "the word error in a payload is not a failure",
      !CallCapture.reportsFailure(
        bytes(#"{"jsonrpc":"2.0","id":1,"result":{"content":[{"text":"no error found"}]}}"#)))
    check("rubbish is not a failure", !CallCapture.reportsFailure(bytes("{[")))

    print("\nCall capture: malformed input")

    check(
      "no params yields nil", CallCapture.arguments(tool: "t", params: nil, mode: .arguments) == nil
    )
    check(
      "no arguments key yields nil",
      CallCapture.arguments(tool: "t", params: ["name": "t"], mode: .arguments) == nil)
    check(
      "empty arguments yield nil",
      CallCapture.arguments(tool: "t", params: params("t", [:]), mode: .arguments) == nil)
    check("no frame yields nil", CallCapture.result(nil, mode: .argumentsAndResults) == nil)
    check(
      "a frame with neither result nor error yields nil",
      CallCapture.result(["jsonrpc": "2.0"], mode: .argumentsAndResults) == nil)

    print("\nCall capture: the size cap")

    let long = String(repeating: "a", count: 10_000)
    let capped = CallCapture.truncate(long, to: 4096)
    check("truncation bounds the byte count", capped.utf8.count < 4200)
    check("and says how much went", capped.contains("+5904 bytes"))
    check("short text is untouched", CallCapture.truncate("hi", to: 4096) == "hi")

    // A cut landing mid-scalar would produce something that is not a String.
    // é is two UTF-8 bytes, so a cap of 3 must stop after the first one.
    let multibyte = String(repeating: "é", count: 100)
    let cut = CallCapture.truncate(multibyte, to: 3)
    check("a cut lands on a character boundary", cut.hasPrefix("é") && !cut.hasPrefix("éé"))
    check("multibyte truncation still reports bytes", cut.contains("bytes"))

    let big = CallCapture.arguments(
      tool: "t", params: params("t", ["body": long]), mode: .arguments)
    check("a captured argument is capped", (big?.utf8.count ?? 0) < 4200)

    // MARK: - The catalog's auth kinds
    //
    // The generator refuses these at build time, which is the real guard. They
    // are asserted here too because the generator only runs when somebody edits
    // `servers.json`, and a hand-edit to the generated Swift would sail past
    // it — while `make unit` runs on every change.

    // MARK: - Decoding what a child says about its own login

    print("\nTool replies: the isError-in-a-result trap")

    // The exact envelope mcp-reddit's `ok()` produces.
    func reply(_ text: String, isError: Bool? = nil) -> [String: Any] {
      var out: [String: Any] = ["content": [["type": "text", "text": text]]]
      if let isError { out["isError"] = isError }
      return out
    }

    let status = try? ToolReply.decode(reply(#"{"signedIn": true, "mode": "user"}"#))
    check("a signed-in status decodes", status?["signedIn"] as? Bool == true)

    let out = try? ToolReply.decode(reply(#"{"signedIn": false}"#))
    check("a signed-out status decodes", out?["signedIn"] as? Bool == false)

    // The whole reason this is a separate type. A failed tool answers 200 with
    // a *result*, so anything reading only the JSON-RPC layer calls this a
    // success — and a refused login would be reported as a completed one.
    var refusedMessage: String?
    do {
      _ = try ToolReply.decode(reply(#"{"error": "no client id"}"#, isError: true))
      check("an isError result throws", false)
    } catch {
      refusedMessage = error.localizedDescription
      check("an isError result throws", true)
    }
    check("and carries the tool's own reason", refusedMessage == "no client id")

    // `isError` with no `error` key still has to throw, or a refusal with an
    // unexpected body reads as a success.
    do {
      _ = try ToolReply.decode(reply(#"{"detail": "nope"}"#, isError: true))
      check("an isError result with no error key still throws", false)
    } catch {
      check("an isError result with no error key still throws", true)
    }

    check(
      "isError:false is not a refusal",
      (try? ToolReply.decode(reply(#"{"signedIn": true}"#, isError: false))) != nil)

    // Text split across blocks is one JSON document, not two.
    let split: [String: Any] = [
      "content": [
        ["type": "text", "text": #"{"signedIn":"#], ["type": "text", "text": " true}"],
      ]
    ]
    check(
      "text split across content blocks is joined",
      (try? ToolReply.decode(split))?["signedIn"] as? Bool == true)

    for (label, bad) in [
      ("no content", [String: Any]()),
      ("content is not a list", ["content": "hi"] as [String: Any]),
      ("text is not JSON", reply("not json at all")),
      ("payload is a JSON array", reply("[1, 2, 3]")),
    ] {
      check("malformed throws: \(label)", (try? ToolReply.decode(bad)) == nil)
    }

    print("\nThe catalog: auth kinds")
    let catalog = ServerCatalog.all

    for server in catalog {
      let isChild: Bool
      switch server.transport {
      case .child: isChild = true
      default: isChild = false
      }
      for mode in server.authModes {
        switch mode.kind {
        case .env:
          check(
            "\(server.id)/\(mode.id): an env mode names variables", !mode.env.isEmpty)
        case .oauth:
          // Bastion is the client here, and it discovers against an endpoint.
          check("\(server.id)/\(mode.id): an oauth mode is remote", !isChild)
          check("\(server.id)/\(mode.id): an oauth mode names no variables", mode.env.isEmpty)
        case .childOAuth:
          // The mirror image: there has to be a child to call the tools on.
          check("\(server.id)/\(mode.id): a childOAuth mode is a child", isChild)
          check("\(server.id)/\(mode.id): a childOAuth mode names no variables", mode.env.isEmpty)
          // A missing name is a button that fails at -32601 on click, which is
          // the failure this whole feature exists to avoid.
          check(
            "\(server.id)/\(mode.id): a childOAuth mode names its three tools",
            !(mode.loginTool ?? "").isEmpty && !(mode.statusTool ?? "").isEmpty
              && !(mode.logoutTool ?? "").isEmpty)
        }
        check(
          "\(server.id)/\(mode.id): only childOAuth carries tool names",
          mode.kind == .childOAuth
            || (mode.loginTool == nil && mode.statusTool == nil && mode.logoutTool == nil))
      }
    }

    let reddit = catalog.first { $0.id == "reddit" }
    check("reddit offers a sign-in", reddit?.authModes.contains { $0.isInteractive } == true)

    // No variables is allowed in two shapes only, the same two the generator
    // lets through. Anything else with an empty list is an entry whose
    // variables were forgotten.
    for server in catalog where server.env.isEmpty {
      check(
        "\(server.id): no variables, because it is a system command or signs in",
        server.command != nil || server.authModes.contains { $0.kind == .oauth })
    }
    let producthunt = catalog.first { $0.id == "producthunt" }
    check(
      "producthunt signs in and offers nothing to type",
      producthunt?.authModes.map(\.kind) == [.oauth] && producthunt?.env.isEmpty == true)
    // The five tools its own annotations call writes, measured 2026-11-09.
    check(
      "producthunt hides its five write tools with writes off",
      Set(producthunt?.writeTools ?? []) == [
        "prepare_launch_asset", "start_launch", "submit_feedback", "submit_launch",
        "update_launch",
      ])

    print("\nCustom entries: auth modes")
    typealias Var = BastionServer.AuthMode.CustomVariable
    let key = Var(name: "ACME_KEY", isRequired: false, isSecret: true)
    let tenant = Var(name: "ACME_TENANT", isRequired: true, isSecret: false)
    let pinned = Var(name: "ACME_PINNED", isRequired: true, isSecret: true)
    check(
      "off: a custom entry makes no claim",
      BastionServer.AuthMode.custom(oauth: false, isRemote: true, variables: [key]).isEmpty)
    check(
      "a package never gets a sign in, even asked",
      BastionServer.AuthMode.custom(oauth: true, isRemote: false, variables: [key]).isEmpty)
    let bare = BastionServer.AuthMode.custom(oauth: true, isRemote: true, variables: [])
    check(
      "nothing to type: the sign in is the only way in",
      bare.map(\.kind) == [.oauth] && bare.first?.env.isEmpty == true)
    let both = BastionServer.AuthMode.custom(
      oauth: true, isRemote: true, variables: [key, tenant, pinned])
    check(
      "an optional secret is the alternative to signing in",
      both.map(\.kind) == [.oauth, .env] && both.last?.env == ["ACME_KEY"])
    // A required variable is required in every mode, so naming it in one
    // would make the sign in unsatisfiable until it was typed anyway.
    check(
      "a required variable is never offered as the alternative",
      !both.contains { $0.env.contains("ACME_TENANT") || $0.env.contains("ACME_PINNED") })
    check(
      "only required or non-secret variables: still only the sign in",
      BastionServer.AuthMode.custom(oauth: true, isRemote: true, variables: [tenant, pinned])
        .map(\.kind) == [.oauth])

    print("\nThe catalog: system commands")
    // The one transport that names a command line. The generator holds these
    // rules too; asserting them on the compiled catalog is what catches a
    // hand edit to the generated region, which the generator never sees.
    let systems = catalog.filter { $0.command != nil }
    check("the catalog carries at least one system command", !systems.isEmpty)
    for server in systems {
      let command = server.command!
      check(
        "\(server.id): the executable sits directly under /usr/bin",
        command.executable.deletingLastPathComponent().path == "/usr/bin")
      check(
        "\(server.id): the arguments are plain words",
        command.arguments.allSatisfy {
          $0.range(of: #"^[a-z][a-z0-9-]*$"#, options: .regularExpression) != nil
        })
      check("\(server.id): installs nothing", server.package == nil)
      check("\(server.id): takes no variables", server.env.isEmpty)
      check("\(server.id): sets no gate variable", server.gateValue(allowWrites: true) == nil)
      check(
        "\(server.id): has a write path exactly when it names write tools",
        server.hasWritePath == !server.writeTools.isEmpty)
    }

    let xcode = catalog.first { $0.id == "xcode" }
    check("xcode runs xcrun mcpbridge", xcode?.command?.commandLine == "/usr/bin/xcrun mcpbridge")
    // Measured names, from a live tools/list. Writes off hides edits and code
    // execution; building, running and testing stay, or a read-only profile
    // could do nothing but read.
    let xcodeTools = [
      "XcodeRead", "XcodeWrite", "XcodeRM", "BuildProject", "RunAllTests", "RunCodeSnippet",
      "InvokeDebuggerCommand", "DeviceInteractionSynthesize",
    ].map { ["name": $0] as [String: Any] }
    let visible = Set(
      WriteGate.visibleTools(
        in: xcodeTools, declared: xcode?.writeTools ?? [], annotated: [], allowWrites: false
      ).compactMap { $0["name"] as? String })
    check(
      "xcode with writes off hides edits and code execution",
      visible.isDisjoint(with: ["XcodeWrite", "XcodeRM", "RunCodeSnippet", "InvokeDebuggerCommand"])
    )
    check(
      "xcode with writes off keeps reads, builds, tests and device input",
      visible == ["XcodeRead", "BuildProject", "RunAllTests", "DeviceInteractionSynthesize"])

    print("\nThe catalog: per-profile callbacks")
    for server in catalog {
      let named = Set(server.env.map(\.name))
      for callback in server.callbackEnv {
        check("\(server.id): \(callback.name) is a real variable", named.contains(callback.name))
        // Without {port} the template is a constant, which is the collision
        // the field exists to remove.
        check(
          "\(server.id): \(callback.name) is templated on the port",
          callback.format.contains("{port}"))
        let url = callback.url(port: 51234)
        check("\(server.id): \(callback.name) substitutes the port", url.contains("51234"))
        check(
          "\(server.id): \(callback.name) leaves no placeholder", !url.contains("{port}"))
        // A callback that is not loopback would send an authorization code to
        // somebody else's machine.
        check(
          "\(server.id): \(callback.name) stays on loopback",
          url.hasPrefix("http://127.0.0.1:"))
      }
    }

    // MARK: - The audit chain
    //
    // Everything here is invisible when it goes wrong: a chain that verifies a
    // forged log, or one that cries tamper over a log nobody touched, both look
    // exactly like a chain that works until somebody depends on the answer.

    func record(_ seq: Int, _ text: String, prev: String, args: String? = nil)
      -> AuditChain.Record
    {
      AuditChain.seal(
        AuditChain.Record(
          seq: seq, at: Date(timeIntervalSince1970: 1_756_000_000 + Double(seq)),
          origin: "prod/shopify", kind: .call, text: text, args: args, prev: prev))
    }

    /// A sealed run of `count` records, each linked to the one before.
    func chain(_ count: Int, from: String = AuditChain.genesis) -> [AuditChain.Record] {
      var out: [AuditChain.Record] = []
      var prev = from
      for seq in 1...count {
        let sealed = record(seq, "tool_\(seq)", prev: prev)
        out.append(sealed)
        prev = sealed.hash
      }
      return out
    }

    print("\nAudit chain: a sequence nobody touched")

    let clean = chain(5)
    let cleanLines = clean.map { AuditChain.line($0) }
    let cleanReport = AuditChain.verify(lines: cleanLines)
    check("five records verify", cleanReport.isIntact)
    check("and are all counted", cleanReport.records == 5)
    check("the head is the last hash", cleanReport.head == clean[4].hash)
    check(
      "a blank line is skipped, not failed", AuditChain.verify(lines: cleanLines + [""]).isIntact)
    check(
      "an empty log verifies as genesis", AuditChain.verify(lines: []).head == AuditChain.genesis)

    print("\nAudit chain: tampering")

    // An edited field. The record still parses and still links; only its own
    // hash stops matching, which is the whole point of hashing the fields.
    var edited = cleanLines
    edited[2] = edited[2].replacingOccurrences(of: "tool_3", with: "tool_X")
    let editedReport = AuditChain.verify(lines: edited)
    check("an edited field is caught", !editedReport.isIntact)
    check("and is named by its seq", editedReport.failures.contains(.brokenHash(seq: 3)))

    // A deleted middle record. Nothing is edited, so every hash still matches
    // its own body — the break is the LINK, which is the reason `prev` exists.
    var deleted = cleanLines
    deleted.remove(at: 2)
    let deletedReport = AuditChain.verify(lines: deleted)
    check("a deleted middle record is caught", !deletedReport.isIntact)
    check(
      "as a broken link on the record after it",
      deletedReport.failures.contains(.brokenLink(seq: 4)))
    check("and as a gap in the sequence", deletedReport.failures.contains(.outOfOrder(seq: 4)))

    // Reordering. Hashes still match their bodies; the links do not.
    var swapped = cleanLines
    swapped.swapAt(1, 2)
    check("a reordered pair is caught", !AuditChain.verify(lines: swapped).isIntact)

    // THE ONE A CHAIN CANNOT CATCH, and the reason the manifest carries a
    // count. Lopping off the tail leaves a shorter, perfectly valid chain.
    let truncated = Array(cleanLines.prefix(3))
    let truncatedReport = AuditChain.verify(lines: truncated)
    check("a truncated tail still verifies", truncatedReport.isIntact)
    check("but the count is lower", truncatedReport.records == 3)
    check("and the head has moved back", truncatedReport.head == clean[2].hash)

    check(
      "a corrupt line is reported by line number",
      AuditChain.verify(lines: ["{not json"]).failures == [.unreadable(line: 1)])
    check(
      "a record from a future format is refused rather than hashed",
      AuditChain.verify(lines: [cleanLines[0].replacingOccurrences(of: "\"v\":1", with: "\"v\":9")])
        .failures.contains(.unknownVersion(line: 1, version: 9)))

    print("\nAudit chain: segments")

    // Retention prunes whole segments, so a segment must link to the one
    // before it. Verified against the right head it is intact; against genesis
    // it is a broken link on its first record, which is what stops a dropped
    // segment from passing as a complete log.
    let second = chain(3, from: clean[4].hash).map { AuditChain.line($0) }
    check(
      "a segment verifies from the previous head",
      AuditChain.verify(lines: second, from: clean[4].hash).isIntact)
    check(
      "and fails from genesis",
      AuditChain.verify(lines: second).failures.contains(.brokenLink(seq: 1)))

    print("\nAudit chain: what retention leaves on disk")
    // Retention drops whole segments, oldest first. The verifier and the
    // export both checked the first surviving one against genesis, so from the
    // first prune on, a log nobody touched reported a broken link and every
    // export said intact: false.
    let third = chain(2, from: chain(3, from: clean[4].hash)[2].hash).map { AuditChain.line($0) }
    let allThree = AuditChain.verify(segments: [(1, cleanLines), (2, second), (3, third)])
    check("all three segments verify as one chain", allThree.report.isIntact)
    check("and nothing is said to be missing", allThree.truncatedBefore == nil)
    let pruned = AuditChain.verify(segments: [(2, second), (3, third)])
    check("with the oldest pruned, the rest still verify", pruned.report.isIntact)
    check("and say where the log now starts", pruned.truncatedBefore == 2)
    check("counting only what is there", pruned.report.records == 5)
    let gap = AuditChain.verify(segments: [(1, cleanLines), (3, third)])
    check("a segment missing from the middle is still a broken link", !gap.report.isIntact)
    check(
      "a first segment with its opening record cut is not passed off as a prune",
      !AuditChain.verify(segments: [(1, Array(cleanLines.dropFirst()))]).report.isIntact)

    print("\nAudit chain: the export manifest")

    // These bytes are what a signature is taken over, so a change to them is a
    // change to what "signed" means. The export path is otherwise reachable
    // only through a save panel, which no check can click.
    let described = [
      AuditChain.SegmentEntry(name: "audit-0001.jsonl", records: 5, sha256: "aa"),
      AuditChain.SegmentEntry(name: "audit-0002.jsonl", records: 3, sha256: "bb"),
    ]
    let card = AuditChain.manifest(
      app: "Bastion 1.1.0", exportedAt: Date(timeIntervalSince1970: 1_756_000_000),
      records: 8, segments: described, head: "c17b", intact: true)

    check(
      "the manifest parses as JSON",
      (try? JSONSerialization.jsonObject(with: Data(card.utf8))) != nil)
    let decoded =
      (try? JSONSerialization.jsonObject(with: Data(card.utf8))) as? [String: Any] ?? [:]
    check("it names the format", decoded["format"] as? String == "bastion-audit")
    check("and the version", decoded["version"] as? Int == AuditChain.version)
    // The count is the only thing that makes a truncated export visible, since
    // a shortened chain still verifies.
    check("it carries the record count", decoded["records"] as? Int == 8)
    check("and the chain head", decoded["head"] as? String == "c17b")
    check("and every segment", (decoded["segments"] as? [Any])?.count == 2)
    check("with each segment's digest", card.contains("\"sha256\":\"aa\""))
    // Pinned to the exact instant, not just the shape: a formatter that
    // followed the machine's calendar or zone would write a manifest that
    // verifies where it was made and nowhere else, and a loose check would
    // never notice.
    check("the timestamp is that instant in UTC", card.contains("2025-08-24T01:46:40.000Z"))

    // Deterministic for fixed inputs, or a signature could not be checked twice.
    let again = AuditChain.manifest(
      app: "Bastion 1.1.0", exportedAt: Date(timeIntervalSince1970: 1_756_000_000),
      records: 8, segments: described, head: "c17b", intact: true)
    check("building it twice gives the same bytes", again == card)
    check(
      "and a different head gives different bytes",
      AuditChain.manifest(
        app: "Bastion 1.1.0", exportedAt: Date(timeIntervalSince1970: 1_756_000_000),
        records: 8, segments: described, head: "dead", intact: true) != card)
    check(
      "a failed verification is recorded rather than hidden",
      AuditChain.manifest(
        app: "Bastion 1.1.0", exportedAt: Date(timeIntervalSince1970: 1_756_000_000),
        records: 8, segments: described, head: "c17b", intact: false
      ).contains("\"intact\":false"))

    print("\nAudit chain: the canonical form")

    // The hash is taken over bytes a verifier must be able to rebuild. These
    // are the inputs most likely to make two implementations disagree.
    let quoted = record(1, "tool", prev: AuditChain.genesis, args: #"{"q":"he said \"hi\""}"#)
    check(
      "quotes survive a round trip", AuditChain.verify(lines: [AuditChain.line(quoted)]).isIntact)
    let newline = record(1, "tool", prev: AuditChain.genesis, args: "line1\nline2\ttab")
    check("newlines and tabs do", AuditChain.verify(lines: [AuditChain.line(newline)]).isIntact)
    let unicode = record(1, "tool", prev: AuditChain.genesis, args: #"{"note":"café 🔒 日本"}"#)
    check("multibyte text does", AuditChain.verify(lines: [AuditChain.line(unicode)]).isIntact)
    let control = record(1, "tool", prev: AuditChain.genesis, args: "bell\u{07}null-ish\u{01}")
    check("control characters do", AuditChain.verify(lines: [AuditChain.line(control)]).isIntact)

    // Sealing twice must not change anything, or a record re-read and re-sealed
    // would look edited.
    check("sealing is deterministic", AuditChain.seal(quoted).hash == quoted.hash)
    // And an omitted optional must not be written as null: a writer and a
    // verifier that disagree about that produce different bytes.
    check(
      "an absent argument is omitted, not nulled",
      !AuditChain.canonical(record(1, "t", prev: AuditChain.genesis)).contains("args"))

    // MARK: - Searching the log

    print("\nLog search: what a query matches")

    func row(
      _ text: String, origin: String = "prod/shopify", args: String? = nil,
      result: String? = nil
    ) -> LogStore.Entry {
      LogStore.Entry(
        at: Date(), origin: origin, level: .call, text: text, arguments: args, result: result)
    }

    let order = row(
      "shopify_get_order", args: #"{"id":"gid://shopify/Order/992"}"#,
      result: #"{"total":"48.20"}"#)

    check("the tool name matches", order.matches("get_order"))
    check("the profile matches", order.matches("prod"))
    // The reason to search a log at all: the identifier is in the arguments,
    // not in the tool name.
    check("an argument matches", order.matches("992"))
    check("a result matches", order.matches("48.20"))
    check("something absent does not", !order.matches("keycloak"))

    check("case is ignored", order.matches("SHOPIFY_GET_ORDER"))
    check("in payloads too", order.matches("ORDER/992"))
    check("accents are ignored", row("café_tool").matches("cafe"))
    check("a row with no payload still matches its name", row("ping").matches("ping"))
    check("and does not match a payload it does not have", !row("ping").matches("992"))

    print("\nLog search: a match the row would not show")

    // A payload is previewed at a fixed length, so a match past that point
    // lists a row with no visible reason for being there — which reads as a
    // bug rather than as a truncation. `FeedRow` opens such a row itself.
    let buried = row("tool", args: String(repeating: "x", count: 300) + "needle")
    check("a match past the preview is flagged", buried.matchIsHidden("needle", preview: 160))
    check(
      "a match inside the preview is not",
      !row("tool", args: "needle" + String(repeating: "x", count: 300))
        .matchIsHidden("needle", preview: 160))
    check("a match in the tool name is not", !order.matchIsHidden("get_order", preview: 160))
    check("a match in the origin is not", !order.matchIsHidden("prod", preview: 160))
    check("a row that does not match at all is not", !order.matchIsHidden("absent", preview: 160))
    check("an empty query flags nothing", !buried.matchIsHidden("", preview: 160))

    print("\nTool cost: what one tools/list entry weighs")

    // The entry a server actually sends, not the trimmed object Bastion keeps.
    // These are the checks that pin that decision: every field a client is sent
    // has to cost something, or the figure under-reports the thing it names.
    let base: [String: Any] = ["name": "list_apps", "description": "List every app."]
    check("an empty entry is two braces", ToolCost.bytes(of: [:]) == 2)
    check("one pair is exactly its JSON", ToolCost.bytes(of: ["name": "a"]) == 12)
    check(
      "key order does not change the size",
      ToolCost.bytes(of: ["a": "1", "b": "2"]) == ToolCost.bytes(of: ["b": "2", "a": "1"]))
    check(
      "non-ASCII is counted in UTF-8, not graphemes",
      ToolCost.bytes(of: ["name": "\u{e9}"]) - ToolCost.bytes(of: ["name": "e"]) == 1)
    check(
      "outputSchema costs, though MCPTool drops it",
      ToolCost.bytes(of: base.merging(["outputSchema": ["type": "object"]]) { a, _ in a })
        > ToolCost.bytes(of: base))
    check(
      "annotations cost, though MCPTool keeps one flag of them",
      ToolCost.bytes(of: base.merging(["annotations": ["readOnlyHint": true]]) { a, _ in a })
        > ToolCost.bytes(of: base))
    check(
      "title costs, though MCPTool drops it",
      ToolCost.bytes(of: base.merging(["title": "List apps"]) { a, _ in a })
        > ToolCost.bytes(of: base))
    check(
      "a description is never truncated, unlike the chat estimate",
      ToolCost.bytes(of: ["d": String(repeating: "x", count: 1000)])
        - ToolCost.bytes(of: ["d": String(repeating: "x", count: 300)]) == 700)

    print("\nTool cost: bytes to tokens, and tokens to a sentence")

    check("a partial token is not billed", ToolCost.tokens(bytes: 3) == 0)
    check("four bytes are one token", ToolCost.tokens(bytes: 4) == 1)
    check("seven bytes are still one", ToolCost.tokens(bytes: 7) == 1)
    // Why `MCPTool.wireBytes` is bytes: floored parts never oversum the whole,
    // so a per-tool column cannot add up to more than the total beside it.
    check(
      "the parts never exceed the whole",
      ToolCost.tokens(bytes: 7 + 7) >= ToolCost.tokens(bytes: 7) + ToolCost.tokens(bytes: 7))
    check("and here it is strictly greater", ToolCost.tokens(bytes: 7 + 7) == 3)

    check("under a thousand is exact", ToolCost.short(999) == "999")
    check("a round thousand drops the decimal", ToolCost.short(1000) == "1k")
    check("and rounds down to it", ToolCost.short(1049) == "1k")
    check("and up off it", ToolCost.short(1050) == "1.1k")
    check("a real figure reads as one", ToolCost.short(12_345) == "12.3k")
    check("rounding is half-up", ToolCost.short(12_350) == "12.4k")

    // One hedge, chosen in one place, so two call sites cannot disagree about
    // whether the number is a floor.
    check("a whole list is hedged with 'about'", ToolCost.phrase(bytes: 63_000).contains("about"))
    check(
      "a paginated one is hedged with 'at least'",
      ToolCost.phrase(bytes: 63_000, partial: true).contains("at least"))
    check(
      "and never with both",
      !ToolCost.phrase(bytes: 63_000, partial: true).contains("about"))

    // The millions tier, which arrived with the statistics pane: it is the
    // first caller that sums a month of result bytes rather than weighing one
    // listing, and "1014.4k" is a figure the reader has to convert themselves.
    check("a million rounds to one M", ToolCost.short(1_000_000) == "1M")
    check("and keeps one decimal", ToolCost.short(1_240_000) == "1.2M")
    check("and rounds it", ToolCost.short(1_014_400) == "1M")
    check("a big one still reads", ToolCost.short(12_500_000) == "12.5M")
    // The handover is on the ROUNDED thousands, or this reads "1000k".
    check("just under a million hands over cleanly", ToolCost.short(999_999) == "1M")
    check("while the k tier is untouched", ToolCost.short(15_800) == "15.8k")
    check("including its own boundary", ToolCost.short(999_000) == "999k")

    print("\nTool cost: whether a stored figure still describes the profile")

    func isCurrent(_ mv: String?, _ mw: Bool, _ v: String?, _ w: Bool) -> Bool {
      ToolCost.isCurrent(
        measuredVersion: mv, measuredAllowWrites: mw, version: v, allowWrites: w)
    }
    check("an unchanged profile keeps its figure", isCurrent("1.2.0", false, "1.2.0", false))
    check("an npm update drops it", !isCurrent("1.2.0", false, "1.3.0", false))
    check("flipping the write gate drops it", !isCurrent("1.2.0", false, "1.2.0", true))
    check("and flipping it back drops it too", !isCurrent("1.2.0", true, "1.2.0", false))
    // A remote server has no package to compare, so nil matching nil has to be
    // a match or its figure could never be shown at all.
    check("a remote server ages out on the gate alone", isCurrent(nil, true, nil, true))
    check("but still ages out on it", !isCurrent(nil, true, nil, false))
    // An uninstalled package reads as nil. Treating that as "unchanged" would
    // keep a figure alive across the one event that most surely invalidates it.
    check("a package that went away drops it", !isCurrent("1.2.0", false, nil, false))
    check("and one that appeared drops it", !isCurrent(nil, false, "1.2.0", false))

    print("\nUsage rollup: plumbing is not usage")

    for method in ["initialize", "server/discover", "tools/list", "prompts/list", "ping"] {
      check("\(method) is plumbing", CallStatsRollup.isPlumbing(method, isTool: false))
    }
    // Every listing the dialect annotates, so a listing added there cannot
    // quietly start topping the ranking here.
    check(
      "every annotated listing is plumbing",
      Dialect.listMethods.allSatisfy { CallStatsRollup.isPlumbing($0, isTool: false) })
    for method in ["resources/read", "prompts/get", "completion/complete"] {
      check("but \(method) is usage", !CallStatsRollup.isPlumbing(method, isTool: false))
    }
    // A tool is matched by name, and a server is free to name one after a method.
    check(
      "and a tool named like a method is still a tool",
      !CallStatsRollup.isPlumbing("ping", isTool: true))

    print("\nUsage rollup: percentiles read off a histogram")

    typealias Bucket = CallStatsRollup.Bucket

    // A hundred samples with a known shape: ninety fast, ten slow. The p50 must
    // land in the fast band and the p95 in the slow one, and neither may escape
    // the bucket it was found in — interpolation inside a bucket is the whole
    // reason this is not just "the bucket's upper bound".
    var spread = Bucket()
    for _ in 0..<90 { spread.record(milliseconds: 30, bytes: 100, failed: false) }
    for _ in 0..<10 { spread.record(milliseconds: 3_000, bytes: 100, failed: false) }
    let spreadMedian = spread.percentile(0.5)
    let spreadTail = spread.percentile(0.95)
    check("the median lands in the band that holds it", (spreadMedian?.milliseconds ?? 0) > 25)
    check("and not past its upper bound", (spreadMedian?.milliseconds ?? .max) <= 50)
    check("the 95th lands in the slow band", (spreadTail?.milliseconds ?? 0) > 2_500)
    check("and not past its upper bound", (spreadTail?.milliseconds ?? .max) <= 5_000)
    check("neither is a floor", !(spreadMedian?.isFloor ?? true) && !(spreadTail?.isFloor ?? true))

    // The open-ended top bucket. There is no upper bound to interpolate
    // towards, so a number here would be invented. It reports the lower bound
    // and says so, and the phrase changes with it.
    var slow = Bucket()
    for _ in 0..<20 { slow.record(milliseconds: 90_000, bytes: 10, failed: false) }
    check("a percentile in the top bucket is a floor", slow.percentile(0.95)?.isFloor == true)
    check("and it reports the bound it knows", slow.percentile(0.95)?.milliseconds == 60_000)
    check("and the latency says so", slow.latency.p95IsFloor)
    check(
      "and the sentence hedges the other way",
      CallStatsRollup.phrase(milliseconds: 60_000, isFloor: true) == "at least 60s")
    check(
      "while a measured one does not",
      CallStatsRollup.phrase(milliseconds: 240) == "about 240 ms")

    // Nothing measured is not the same fact as measured at zero. A p95 rendered
    // as `0 ms` reads as instantaneous, which is the opposite of unmeasured, so
    // the empty case has to be nil the whole way down.
    let empty = Bucket()
    check("an empty bucket has no percentile", empty.percentile(0.5) == nil)
    check("and no latency at all", empty.latency == CallStatsRollup.Latency.none)
    check("which is not a zero", empty.latency.p50 == nil && empty.latency.max == nil)

    // The maximum is the one statistic a histogram cannot approximate, which is
    // why it is stored exactly beside it. Five hundred sub-millisecond calls and
    // one slow one: the percentiles are coarse, the maximum is not.
    var coarse = Bucket()
    for _ in 0..<500 { coarse.record(milliseconds: 0, bytes: 1, failed: false) }
    coarse.record(milliseconds: 8_111, bytes: 1, failed: false)
    check("the maximum survives a coarse histogram exactly", coarse.latency.max == 8_111)
    check("while the median stays in the fast bucket", (coarse.latency.p50 ?? .max) <= 1)

    // Interpolation runs towards the bucket's upper bound, which no call may
    // have reached. Twenty calls at 30 ms used to report a p95 of 49 beside a
    // maximum of 30, and a lone 260 ms call a p50 of 500.
    var uniform = Bucket()
    for _ in 0..<20 { uniform.record(milliseconds: 30, bytes: 1, failed: false) }
    check("no percentile exceeds the maximum", (uniform.latency.p95 ?? .max) <= 30)
    var lone = Bucket()
    lone.record(milliseconds: 260, bytes: 1, failed: false)
    check("a single call's median is that call", lone.latency.p50 == 260)

    print("\nUsage rollup: merging, which the lock design rests on")

    // `CallStats` accumulates under a plain lock with no ordering preserved,
    // and the argument for that is entirely this: the merge is commutative and
    // associative, so there is nothing for an executor to order. If this ever
    // stops being true the threading design is wrong, not the test.
    var left = Bucket()
    left.record(milliseconds: 12, bytes: 400, failed: false)
    left.record(milliseconds: 900, bytes: 50, failed: true)
    var middle = Bucket()
    middle.record(milliseconds: 4, bytes: 7, failed: false)
    var right = Bucket()
    right.record(milliseconds: 70_000, bytes: 1_000, failed: false)

    check("merging commutes", left.merged(with: right) == right.merged(with: left))
    check(
      "and associates",
      left.merged(with: middle).merged(with: right)
        == left.merged(with: middle.merged(with: right)))
    let summed = left.merged(with: middle).merged(with: right)
    check("calls add", summed.calls == 4)
    check("failures add", summed.failures == 1)
    check("bytes add", summed.bytes == 1_457)
    check("the maximum is a maximum, not a sum", summed.maxMilliseconds == 70_000)
    check("and the histogram keeps every sample", summed.histogram.reduce(0, +) == 4)
    check("merging an empty bucket changes nothing", left.merged(with: Bucket()) == left)

    print("\nUsage rollup: which day an instant belongs to")

    // A fixed offset rather than Calendar, because this runs on the gateway's
    // hot path. The property that matters is that every instant lands in
    // exactly one day and that a boundary is a boundary.
    let paris = 3_600
    let dayStart = CallStatsRollup.startOfDay(20_000, secondsFromGMT: paris)
    let lateNight = dayStart.addingTimeInterval(86_399)
    let justAfter = dayStart.addingTimeInterval(86_401)
    check(
      "midnight opens the day it names",
      CallStatsRollup.day(for: dayStart, secondsFromGMT: paris) == 20_000)
    check(
      "a second before the next one is still that day",
      CallStatsRollup.day(for: lateNight, secondsFromGMT: paris) == 20_000)
    check(
      "and a second after it is the next",
      CallStatsRollup.day(for: justAfter, secondsFromGMT: paris) == 20_001)
    // Summer time moves the boundary by an hour. Each instant still belongs to
    // one day, which is all the rollup needs; the day is simply an hour longer.
    let summer = 7_200
    check(
      "a shifted offset still maps an instant to one day",
      CallStatsRollup.day(for: dayStart, secondsFromGMT: summer) == 20_000)
    // The day number is cached and refreshed at most once a minute, so a sample
    // within a minute of midnight can land in the previous day. It must never
    // skip one.
    check(
      "a minute-stale cache is at worst one day behind, never two",
      CallStatsRollup.day(for: justAfter.addingTimeInterval(-60), secondsFromGMT: paris) >= 20_000)
    // Before 1970 is not a real case, but a rounded-towards-zero division would
    // put two different days on the same number, and that is worth ruling out.
    check(
      "days before the epoch still descend",
      CallStatsRollup.day(forSecondsSince1970: -1, secondsFromGMT: 0) == -1)

    print("\nUsage rollup: retention")

    func day(_ number: CallStatsRollup.DayNumber, rows: Int = 0) -> CallStatsRollup.Day {
      var filled = CallStatsRollup.Day(day: number)
      var bucket = Bucket()
      bucket.record(milliseconds: 40, bytes: 900, failed: false)
      filled.rows = (0..<rows).map {
        CallStatsRollup.CallRow(
          profile: "prod", server: "shopify", label: "get_order_\($0)", isTool: true, bucket: bucket
        )
      }
      return filled
    }

    let history = (100...130).map { day($0) }
    let kept = CallStatsRollup.prune(history, today: 130, maxDays: 7, maxBytes: 0)
    check("retention keeps exactly the window", kept.count == 7)
    // The boundary day is inside the window, not outside it. An off-by-one here
    // silently shortens every range in the product by a day.
    check("including the oldest day still inside it", kept.first?.day == 124)
    check("and today", kept.last?.day == 130)
    check(
      "a day from the future is not kept",
      CallStatsRollup.prune([day(200)], today: 130, maxDays: 7, maxBytes: 0).isEmpty)

    // The byte ceiling is the second bound, and it drops oldest first — the day
    // count stopped being a bound once one day could hold hundreds of rows.
    let fat = (1...20).map { day($0, rows: 40) }
    let ceiling = CallStatsRollup.encodedSize(of: Array(fat.suffix(5)))
    let trimmed = CallStatsRollup.prune(fat, today: 20, maxDays: 90, maxBytes: ceiling)
    check("the byte ceiling drops days", trimmed.count < fat.count)
    check("oldest first", trimmed.last?.day == 20)
    check("and it stops at the budget", CallStatsRollup.encodedSize(of: trimmed) <= ceiling)
    check(
      "a budget smaller than one day still keeps one",
      CallStatsRollup.prune(fat, today: 20, maxDays: 90, maxBytes: 1).count == 1)

    print("\nUsage rollup: a renamed profile")

    var one = Bucket()
    one.record(milliseconds: 40, bytes: 100, failed: false)
    var two = Bucket()
    two.record(milliseconds: 900, bytes: 50, failed: true)
    let beforeRename = [
      CallStatsRollup.Day(
        day: 10,
        rows: [
          CallStatsRollup.CallRow(
            profile: "prod", server: "shopify", label: "get_order", isTool: true, bucket: one),
          // A removed profile's leftover under the name being taken.
          CallStatsRollup.CallRow(
            profile: "live", server: "shopify", label: "get_order", isTool: true, bucket: two),
          // Same profile name, another server: not this profile.
          CallStatsRollup.CallRow(
            profile: "prod", server: "stripe", label: "get_order", isTool: true, bucket: one),
        ],
        clients: [
          CallStatsRollup.ClientRow(
            client: "code", profile: "prod", server: "shopify", bucket: one),
          CallStatsRollup.ClientRow(
            client: "code", profile: "live", server: "shopify", bucket: two),
        ],
        life: [
          CallStatsRollup.LifeRow(profile: "prod", server: "shopify", starts: 2, exits: 1),
          CallStatsRollup.LifeRow(profile: "live", server: "shopify", starts: 1, restarts: 1),
        ])
    ]
    let renamedDays = CallStatsRollup.renamingProfile(
      beforeRename, from: "prod", to: "live", server: "shopify")
    let renamedDay = renamedDays.first!
    let shopifyRows = renamedDay.rows.filter { $0.server == "shopify" }
    check(
      "the renamed profile's rows carry the new name",
      shopifyRows.allSatisfy { $0.profile == "live" })
    check("and land on a leftover row as one row, not two", shopifyRows.count == 1)
    check("merged rather than overwritten", shopifyRows.first?.bucket == one.merged(with: two))
    check(
      "the same name on another server is left alone",
      renamedDay.rows.contains { $0.server == "stripe" && $0.profile == "prod" })
    check(
      "client rows move and merge too",
      renamedDay.clients.count == 1 && renamedDay.clients.first?.bucket == one.merged(with: two)
        && renamedDay.clients.first?.profile == "live")
    let movedLife = renamedDay.life.first
    check(
      "life rows move and merge too",
      renamedDay.life.count == 1 && movedLife?.profile == "live" && movedLife?.starts == 3
        && movedLife?.restarts == 1 && movedLife?.exits == 1)
    check(
      "a rename that matches nothing changes nothing",
      CallStatsRollup.renamingProfile(beforeRename, from: "nope", to: "x", server: "shopify")
        .first?.rows.count == 3)

    print("\nUsage rollup: the file")

    var round = CallStatsRollup.File()
    var rollupBusy = Bucket()
    rollupBusy.record(milliseconds: 61, bytes: 4_000, failed: false)
    rollupBusy.record(milliseconds: 3_400, bytes: 90, failed: true)
    round.days = [
      CallStatsRollup.Day(
        day: 20_000,
        rows: [
          CallStatsRollup.CallRow(
            profile: "prod", server: "shopify", label: "get_order", isTool: true, bucket: rollupBusy
          )
        ],
        clients: [
          CallStatsRollup.ClientRow(
            client: "claude-code", profile: "prod", server: "shopify", bucket: rollupBusy)
        ],
        life: [
          CallStatsRollup.LifeRow(
            profile: "prod", server: "shopify", starts: 1, restarts: 2, exits: 1,
            savedByGate: 900, savedByFacade: 40_000)
        ])
    ]
    let encoded = try! CallStatsRollup.encoder().encode(round)
    guard case .loaded(let back) = CallStatsRollup.decode(encoded) else {
      check("a file we just wrote reads back", false)
      exit(1)
    }
    check("a file we just wrote reads back", back.days.count == 1)
    check("with its counters intact", back.days[0].rows[0].bucket == rollupBusy)
    check("its client row intact", back.days[0].clients[0].client == "claude-code")
    check("and what the facade saved", back.days[0].life[0].savedByFacade == 40_000)

    // The claim every surface makes on this file's behalf. Counts only: no
    // arguments, no results, no URIs, no ids. A payload leaking in here would
    // make the EULA, the privacy page and the README wrong at once, so the
    // assertion is on the bytes rather than on the intention.
    let rollupWire = String(decoding: encoded, as: UTF8.self)
    check("no argument ever reaches the file", !rollupWire.contains("arguments"))
    check("no result either", !rollupWire.contains("result"))

    // A file from a newer build is refused, not overwritten. A Sparkle rollback
    // must not silently truncate a history it cannot read, which is the one
    // place this deliberately behaves unlike ToolCostStore.
    var future = round
    future.version = CallStatsRollup.version + 1
    let ahead = try! CallStatsRollup.encoder().encode(future)
    if case .refused(let version) = CallStatsRollup.decode(ahead) {
      check("a file from the future is refused", version == CallStatsRollup.version + 1)
    } else {
      check("a file from the future is refused", false)
    }
    // Additive fields decode against an older shape, which is why they are
    // optional and why a row carrying an unknown key must not be fatal.
    let stranger = Data(
      #"{"v":1,"d":[{"d":20000,"rows":[{"p":"a","s":"b","l":"c","t":true,"k":{"n":1,"f":0,"b":2,"ms":3,"mx":3,"h":[1],"future":9}}],"c":[],"l":[]}]}"#
        .utf8)
    if case .loaded(let tolerant) = CallStatsRollup.decode(stranger) {
      check(
        "an unknown key does not stop a row decoding", tolerant.days[0].rows[0].bucket.calls == 1)
      check(
        "and a short histogram reads as zero-padded",
        tolerant.days[0].rows[0].bucket.weight(at: 9) == 0)
    } else {
      check("an unknown key does not stop a row decoding", false)
    }
    check(
      "rubbish is corrupt, not empty",
      {
        if case .corrupt = CallStatsRollup.decode(Data("{[".utf8)) {
          return true
        } else {
          return false
        }
      }())

    print("\nUsage rollup: the cardinality guard")

    // Without a cap, a server with generated tool names grows the file without
    // bound and "a few kilobytes a day" stops being true silently.
    check(
      "a label under the cap is itself",
      CallStatsRollup.label("get_order", existingLabels: 3) == "get_order")
    check(
      "the one past it folds",
      CallStatsRollup.label("get_order", existingLabels: CallStatsRollup.maxLabelsPerServer)
        == CallStatsRollup.otherLabel)
    // The fold truncates the breakdown and not the totals: everything past the
    // cap is still counted, just counted together.
    var breakdown: [String: Bucket] = [:]
    for index in 0..<600 {
      let name = CallStatsRollup.label("tool_\(index)", existingLabels: breakdown.count)
      var bucket = breakdown[name] ?? Bucket()
      bucket.record(milliseconds: 10, bytes: 100, failed: false)
      breakdown[name] = bucket
    }
    check(
      "the breakdown stops at the cap", breakdown.count == CallStatsRollup.maxLabelsPerServer + 1)
    check("and the total is still exact", breakdown.values.reduce(0) { $0 + $1.calls } == 600)

    print("\nUsage rollup: what ninety days actually costs")

    // The size claim, asserted rather than intended. A realistic population is
    // five servers, thirty labels each, plus a handful of clients — held for the
    // full ninety days. If this ever fails, the sentence in the EULA is the
    // thing that broke, not the test.
    var loaded: [CallStatsRollup.Day] = []
    for number in 0..<90 {
      var filled = CallStatsRollup.Day(day: CallStatsRollup.DayNumber(number))
      for server in 0..<5 {
        for label in 0..<30 {
          var bucket = Bucket()
          bucket.record(milliseconds: 40 + label, bytes: 4_000, failed: label % 17 == 0)
          filled.rows.append(
            CallStatsRollup.CallRow(
              profile: "profile\(server)", server: "server\(server)",
              label: "some_tool_name_\(label)", isTool: true, bucket: bucket))
        }
        filled.clients.append(
          CallStatsRollup.ClientRow(
            client: "claude-code", profile: "profile\(server)", server: "server\(server)",
            bucket: Bucket()))
        filled.life.append(
          CallStatsRollup.LifeRow(profile: "profile\(server)", server: "server\(server)", starts: 1)
        )
      }
      loaded.append(filled)
    }
    let ninetyDays = CallStatsRollup.encodedSize(of: loaded)
    print(
      "       (measured: \(ninetyDays / 1_024) KB for ninety days, \(ninetyDays / 90 / 1_024) KB a day)"
    )
    // The ceiling has to leave the ninety-day promise intact for a population
    // nobody realistically exceeds, or retention quietly stops meaning ninety
    // days and the settings control becomes a suggestion.
    check(
      "ninety days of a busy machine fits under the ceiling",
      ninetyDays < CallStatsRollup.defaultMaxBytes)
    check("with room to spare", ninetyDays * 2 < CallStatsRollup.defaultMaxBytes)
    check("and one day stays in the tens of kilobytes", ninetyDays / 90 < 64 * 1_024)
    // Which is also the sentence on the privacy page: a day of this is small
    // enough that nobody needs to be warned about it.
    check(
      "a quiet machine is smaller still", CallStatsRollup.encodedSize(of: [day(1, rows: 6)]) < 2_048
    )

    print("\nTool facade: the index")

    // A tools shaped like a real one: two tools whose names share a stem, one
    // whose only match is in its prose, and one the write gate would hide.
    let tools: [[String: Any]] = [
      ["name": "list_versions", "description": "List every version of an app."],
      ["name": "get_version", "description": "Read one version."],
      ["name": "list_apps", "description": "List apps. Each carries its latest version."],
      [
        "name": "update_app", "description": "Rename an app.",
        "annotations": ["readOnlyHint": false],
      ],
    ]

    check(
      "an empty query returns everything", ToolFacade.search(catalog: tools, query: "").count == 4)
    check(
      "an empty query keeps the tools's own order",
      ToolFacade.search(catalog: tools, query: "").first?.name == "list_versions")
    // The ranking's whole job: a name match beats a match in somebody's prose,
    // or a model asking for "version" is handed `list_apps` first.
    let versions = ToolFacade.search(catalog: tools, query: "version")
    check("a name match outranks a description match", versions.first?.name == "get_version")
    check(
      "but the description match is still returned", versions.contains { $0.name == "list_apps" })
    // Was: a word nothing carries emptied the whole result. That is what told a
    // model searching "version builds submission" against App Store Connect
    // that no tool matched, when one matched everything but the plural.
    check(
      "a word nothing carries no longer empties the result",
      ToolFacade.search(catalog: tools, query: "version nothing").map(\.name)
        == ["get_version", "list_versions", "list_apps"])
    check(
      "and the text names the word that missed",
      ToolFacade.searchText(catalog: tools, query: "version nothing").contains("\"nothing\""))
    check(
      "and says it is not a full match",
      ToolFacade.searchText(catalog: tools, query: "version nothing")
        .hasPrefix("Nothing matches all of"))
    // Both `list_versions` and `list_apps` carry "list" and "version" somewhere,
    // so both are hits — the name match is what decides which comes first.
    check(
      "two terms both matching is a hit",
      ToolFacade.search(catalog: tools, query: "list version").map(\.name).sorted()
        == ["list_apps", "list_versions"])
    check(
      "and the name match leads",
      ToolFacade.search(catalog: tools, query: "list version").first?.name == "list_versions")
    // The other half of that rule, and the one the tier filter exists for:
    // `get_version` carries "version" but not "list", so a tool matching one
    // word of two is dropped as long as something matched both.
    check(
      "a partial match is dropped when a full one exists",
      !ToolFacade.search(catalog: tools, query: "list version")
        .contains { $0.name == "get_version" })
    check(
      "an exact name wins outright",
      ToolFacade.search(catalog: tools, query: "list_apps").first?.name == "list_apps")
    check(
      "matching is case-insensitive",
      ToolFacade.search(catalog: tools, query: "LIST_APPS").first?.name == "list_apps")
    check("a miss is a miss", ToolFacade.search(catalog: tools, query: "kubernetes").isEmpty)
    // Two identical searches have to be two identical strings, or nothing about
    // this file is testable.
    check(
      "the order is stable",
      ToolFacade.search(catalog: tools, query: "list").map(\.name)
        == ToolFacade.search(catalog: tools, query: "list").map(\.name))
    // Stronger than comparing a query to itself, which can only catch genuine
    // nondeterminism. Far more entries tie on rank now, so the name is what
    // keeps two catalogs holding the same tools answering the same way.
    check(
      "ties break on the name, not on the catalog's order",
      ToolFacade.search(catalog: tools.reversed(), query: "version").map(\.name)
        == ToolFacade.search(catalog: tools, query: "version").map(\.name))
    check(
      "the limit is honoured", ToolFacade.search(catalog: tools, query: "", limit: 2).count == 2)

    print("\nTool facade: matching what the model meant")

    // The real App Store Connect entries behind the bug this section exists for.
    // Their exact wording is the test: `list_builds` says "TestFlight" only
    // past `summaryLimit`, and `remove_version_from_submission` says "build"
    // where a model searching for it typed "builds".
    let asc: [[String: Any]] = [
      [
        "name": "app_store_connect_list_builds",
        "description":
          "List builds uploaded for an app (version, upload date, processing state, expiry). "
          + "Filter by version string or processing state to find e.g. the latest VALID build "
          + "for TestFlight.",
      ],
      [
        "name": "app_store_connect_remove_version_from_submission",
        "description":
          "Take a version back off this app's un-submitted draft review submission, returning "
          + "it to PREPARE_FOR_SUBMISSION so its build and metadata can be changed again.",
      ],
      [
        "name": "app_store_connect_create_beta_group",
        "description":
          "Create a TestFlight beta group for an app — the container builds are distributed "
          + "through.",
      ],
      [
        "name": "app_store_connect_set_version_build",
        "description":
          "Attach a build to an App Store version — the last step before submitting. Pass "
          + "detach: true instead of a buildId to remove the currently attached build.",
      ],
    ]

    // The report, verbatim: this returned "No tool matches" against all 85.
    check(
      "the query that started this finds its one tool",
      ToolFacade.search(catalog: asc, query: "version builds submission").map(\.name)
        == ["app_store_connect_remove_version_from_submission"])
    check(
      "and it is a full match, so nothing is hedged",
      !ToolFacade.searchText(catalog: asc, query: "version builds submission")
        .contains("Nothing matches all of"))
    check(
      "a plural still finds the tool that spells it singular",
      ToolFacade.search(catalog: asc, query: "builds")
        .contains { $0.name == "app_store_connect_remove_version_from_submission" })

    // The fold is only ever tried after the exact term missed, so a stem that
    // matches by accident does not merely add noise — it defines the top tier
    // and hides the answer. These four are the guard.
    check("a plural folds", ToolFacade.singular("builds") == "build")
    check("a short word does not, or \"ios\" becomes \"io\"", ToolFacade.singular("ios") == nil)
    check("nor does \"us\", or \"status\" becomes \"statu\"", ToolFacade.singular("status") == nil)
    check("nor \"ss\", or \"class\" becomes \"clas\"", ToolFacade.singular("class") == nil)

    // Searching the whole description, showing the shortened summary. "VALID"
    // is past the cut in `list_builds`, so this found nothing before.
    let valid = ToolFacade.search(catalog: asc, query: "valid")
    check(
      "a word past the summary cut is still searchable",
      valid.map(\.name) == ["app_store_connect_list_builds"])
    check(
      "but the row still shows the shortened summary",
      (valid.first?.summary.count ?? 0) <= ToolFacade.summaryLimit + 1
        && valid.first?.summary.lowercased().contains("valid") == false)
    check(
      "and a word in the tail of one tool still finds the tool that leads with it",
      ToolFacade.search(catalog: asc, query: "testflight build")
        .contains { $0.name == "app_store_connect_list_builds" })

    // How much of the query matched is what picks the tier, so a repeated word
    // must not count twice and a preposition must not count at all.
    check(
      "a repeated word is counted once",
      ToolFacade.queryTerms(in: "version version submission") == ["version", "submission"])
    check(
      "words too short to mean anything are dropped",
      ToolFacade.queryTerms(in: "a to of version") == ["version"])
    check(
      "and a query of nothing but those is an empty query",
      ToolFacade.queryTerms(in: "a to of").isEmpty)

    // A partial tier is low-precision by construction and must not be allowed
    // to fill the window with plausible names.
    let many = (1...15).map { index -> [String: Any] in
      ["name": "tool_\(index)", "description": "Does something with a version."]
    }
    check(
      "a partial match returns fewer rows than a full one",
      ToolFacade.search(catalog: many, query: "version kubernetes").count
        == ToolFacade.partialLimit)
    check(
      "and the text says how much of the query it managed",
      ToolFacade.searchText(catalog: many, query: "version kubernetes")
        .contains("These match 1 of 2"))

    // The partial notice is taken from the tier, not from the words nothing
    // carried — here every word is carried by SOME tool and still no tool
    // carries both, so a notice derived from the misses would have claimed a
    // full match.
    let halves: [[String: Any]] = [
      ["name": "alpha_tool", "description": "Handles the version."],
      ["name": "beta_tool", "description": "Handles the submission."],
    ]
    check(
      "two tools splitting the query between them is still a partial match",
      ToolFacade.searchText(catalog: halves, query: "version submission")
        .hasPrefix("Nothing matches all of 'version submission'. These match 1 of 2 words."))
    check(
      "and it names no missing word, because there is none",
      !ToolFacade.searchText(catalog: halves, query: "version submission")
        .contains("no tool mentions"))

    print("\nTool facade: summaries stay short")

    let wordy = [["name": "a", "description": String(repeating: "x", count: 400)]]
    check(
      "a long description is cut",
      (ToolFacade.search(catalog: wordy, query: "").first?.summary.count ?? 0)
        <= ToolFacade.summaryLimit + 1)
    check(
      "a sentence boundary is preferred to a hard cut",
      ToolFacade.shorten("List every version of an app. " + String(repeating: "x", count: 300))
        == "List every version of an app.")
    check(
      "a short description is left alone",
      ToolFacade.shorten("Read one version.") == "Read one version.")
    check("newlines are flattened", ToolFacade.shorten("one\ntwo") == "one two")
    // A tool with no description at all is common and must not become a blank
    // row with a dangling dash.
    check(
      "a tool with no description still lists",
      ToolFacade.search(catalog: [["name": "bare"]], query: "").first?.summary == "")
    check(
      "and its row carries no separator",
      !ToolFacade.searchText(catalog: [["name": "bare"]], query: "").hasPrefix("bare —"))

    print("\nTool facade: describing one tool")

    check(
      "a known tool comes back as its own entry",
      ToolFacade.describe(catalog: tools, name: "get_version")?.contains("\"Read one version.\"")
        == true)
    check(
      "an unknown tool is nil, not an empty object",
      ToolFacade.describe(catalog: tools, name: "nope") == nil)
    // The near-miss list is what turns a model's typo into a retry that works
    // rather than into the same typo again.
    check(
      "a near miss suggests the real name",
      ToolFacade.describeText(catalog: tools, name: "list_version").contains("list_versions"))
    check(
      "a mistyped name finds the one it meant",
      ToolFacade.nearest(catalog: tools, name: "list_appz").first == "list_apps")
    check(
      "a typo inside a word still finds it",
      ToolFacade.describeText(catalog: tools, name: "list_appz").contains("list_apps"))
    check(
      "a hopeless miss says how to see everything",
      ToolFacade.describeText(catalog: tools, name: "kubernetes").contains(ToolFacade.searchName))

    print("\nTool facade: the declarations")

    let declared = ToolFacade.declarations(
      displayName: "App Store Connect", summary: "Apple's store.", toolCount: 85)
    check("there are exactly three", declared.count == 3)
    // A subset, not an equality: `names` also carries `bastion_call_write_tool`,
    // which is declared only for a server Bastion can classify. The equality is
    // asserted where that case is built, further down.
    check(
      "and every one is a name the router dispatches on",
      Set(declared.compactMap { $0["name"] as? String }).isSubset(of: ToolFacade.names))
    check("the count is stated", (declared[0]["description"] as? String)?.contains("85") == true)
    check(
      "and the server is named",
      (declared[0]["description"] as? String)?.contains("App Store Connect") == true)
    // `bastion_call_tool` dispatches to anything, so the only honest annotation
    // is none: `readOnlyHint: true` would relax a host's confirmation for every
    // write, and `false` would feed `WriteGate` the dispatcher's own name and
    // gate the reads with it.
    let dispatcher = declared.first { $0["name"] as? String == ToolFacade.callName }
    check("the dispatcher claims no read-only hint", dispatcher?["annotations"] == nil)
    check(
      "search does, because a confirmed search is a search nobody runs",
      ((declared[0]["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool) == true)
    // The number the whole feature is spent on.
    let facadeBytes = ToolFacade.declarationBytes(
      displayName: "App Store Connect", summary: "Apple's store.", toolCount: 85)
    check(
      "three declarations cost under a thousand tokens", ToolCost.tokens(bytes: facadeBytes) < 1000)
    check("and are not free either", facadeBytes > 0)
    // The prefix is what makes a collision with the server being fronted
    // impossible rather than unlikely.
    check(
      "every facade name is namespaced", ToolFacade.names.allSatisfy { $0.hasPrefix("bastion_") })

    print("\nTool facade: the floor")

    // The third term of the gate, and the only one that is measured rather than
    // configured. What a fronted server costs — the host's own per-tool approval
    // collapsing onto one dispatcher, its tool search indexing three generic
    // entries — is a fixed price, so a listing that does not pay it back is
    // forwarded whole however the switch is set.

    func floorOf(_ catalog: [[String: Any]], _ name: String = "A Server") -> ToolFacade.Floor? {
      ToolFacade.floor(
        catalog: catalog, displayName: name, summary: "Something.", hasWriteDispatcher: false)
    }

    // The arithmetic first, each term at its own boundary.
    check(
      "six tools clear the count with three declarations",
      ToolFacade.floor(listingBytes: 99_999, listingCount: 6, facadeBytes: 1_500, facadeCount: 3)
        == nil)
    check(
      "five do not",
      ToolFacade.floor(listingBytes: 99_999, listingCount: 5, facadeBytes: 1_500, facadeCount: 3)
        == .tooFewTools)
    check(
      "a fourth declaration raises the bar it has to clear",
      ToolFacade.floor(listingBytes: 99_999, listingCount: 7, facadeBytes: 2_200, facadeCount: 4)
        == .tooFewTools)
    check(
      "and eight clears it",
      ToolFacade.floor(listingBytes: 99_999, listingCount: 8, facadeBytes: 2_200, facadeCount: 4)
        == nil)
    // The byte term, on a listing with tools enough to pass the first.
    check(
      "parity is not a saving",
      ToolFacade.floor(listingBytes: 1_500, listingCount: 20, facadeBytes: 1_500, facadeCount: 3)
        == .notCheaper)
    check(
      "one byte short of the factor is not either",
      ToolFacade.floor(listingBytes: 2_999, listingCount: 20, facadeBytes: 1_500, facadeCount: 3)
        == .notCheaper)
    check(
      "halving the bill is the smallest one that counts",
      ToolFacade.floor(listingBytes: 3_000, listingCount: 20, facadeBytes: 1_500, facadeCount: 3)
        == nil)
    // Order matters for the caption, not for the verdict: a listing failing both
    // is reported as the permanent reason rather than the one that moves.
    check(
      "failing both reads as too few",
      ToolFacade.floor(listingBytes: 10, listingCount: 2, facadeBytes: 1_500, facadeCount: 3)
        == .tooFewTools)

    // A server with nothing on it. Three tools that can reach nothing are worse
    // than an honest empty list, so this has to come out as a floor rather than
    // as an infinite saving over a listing of zero.
    check("an empty catalog is never fronted", floorOf([]) == .tooFewTools)

    // THE CASE THIS EXISTS FOR, and the reason the count term is not a proxy for
    // the bytes. Cloudflare's hosted endpoint exposes a search, a dispatcher and
    // a docs lookup — it already IS this design — and its three descriptions
    // were MEASURED at 6,740 bytes through a live gateway on 2026-09-06. That
    // clears the byte term against ~1.5k of declarations and must still not be
    // fronted: an agent reaching for this server needs all three tools, so the
    // index buys nothing and costs two round trips.
    let selfFronted = (1...3).map { index -> [String: Any] in
      ["name": "t\(index)", "description": String(repeating: "x", count: 2_240)]
    }
    check(
      "a self-fronting server clears the byte term",
      ToolFacade.listingBytes(selfFronted)
        >= ToolFacade.declarationBytes(
          displayName: "Cloudflare", summary: "Something.", toolCount: 3) * ToolFacade.savingFactor)
    check("and is left alone anyway", floorOf(selfFronted, "Cloudflare") == .tooFewTools)

    // And the other direction, on the listing the feature was built for: real
    // App Store Connect entries, repeated to the eighty-five it really exposes.
    let wholeListing = (0..<21).flatMap { round in
      asc.map { entry -> [String: Any] in
        var copy = entry
        copy["name"] = "\((entry["name"] as? String) ?? "t")_\(round)"
        return copy
      }
    }
    check(
      "the listing the feature was built for clears both terms",
      floorOf(wholeListing, "App Store Connect") == nil)
    check(
      "and clears the bytes by much more than the factor",
      ToolFacade.listingBytes(wholeListing)
        >= ToolFacade.declarationBytes(
          displayName: "App Store Connect", summary: "Something.", toolCount: wholeListing.count)
        * ToolFacade.savingFactor * 4)

    // The floor is decided on the same sum the app bills a profile for. Two
    // estimates that could disagree would put a badge reading "26.2k → 1.1k"
    // above a gateway that quietly forwarded all 26.2k.
    check(
      "it bills the listing the way ToolCost does",
      ToolFacade.listingBytes(tools) == tools.reduce(0) { $0 + ToolCost.bytes(of: $1) })
    check(
      "and counts the declarations the way declarations() emits them",
      ToolFacade.declarationCount(hasWriteDispatcher: false)
        == ToolFacade.declarations(displayName: "x", summary: "y", toolCount: 9).count
        && ToolFacade.declarationCount(hasWriteDispatcher: true)
          == ToolFacade.declarations(
            displayName: "x", summary: "y", toolCount: 9, hasWriteDispatcher: true
          ).count
    )

    // ADVERTISING ONLY. `route` goes on dispatching whatever the floor says,
    // because a client holding a list from before the server shrank still has to
    // be able to call through it.
    check(
      "the floor does not reach the dispatcher",
      ToolFacade.route(
        method: "tools/call",
        params: ["name": ToolFacade.searchName, "arguments": ["query": ""]],
        catalog: selfFronted, displayName: "Cloudflare", summary: "Something.") != .passThrough)

    print("\nTool facade: the switch")
    // This binary's own defaults domain, put back as it was found. The string
    // case is the launch argument's shape: `-lazyToolsDefault NO` arrives as
    // "NO", and the capture relied on it while `isOn` read it as on.
    let switchDefaults = UserDefaults.standard
    let foundSwitch = switchDefaults.object(forKey: ToolFacade.defaultsKey)
    switchDefaults.removeObject(forKey: ToolFacade.defaultsKey)
    check("an untouched switch is on", ToolFacade.isOn)
    switchDefaults.set(false, forKey: ToolFacade.defaultsKey)
    check("a switch turned off stays off", !ToolFacade.isOn)
    switchDefaults.set("NO", forKey: ToolFacade.defaultsKey)
    check("and so does one passed as the string a launch argument is", !ToolFacade.isOn)
    switchDefaults.set(foundSwitch, forKey: ToolFacade.defaultsKey)

    print("\nTool facade: which clients need it")

    // The second term of the gate. The profile says whether the listing is big
    // enough to be worth the trade; this says whether the client needs the help
    // at all, and the facade applies only when both agree.
    func defers(_ client: String, _ override: Bool? = nil) -> Bool {
      ToolFacade.clientDefersSchemas(client, override: override)
    }

    check("Claude Code defers, so it is never fronted", defers("claude-code"))
    // Measured 2026-09-08, in both Chat and Cowork — see `clientsDeferringSchemas`.
    // This line asserted the opposite until then, on nothing but the absence of a
    // documented mechanism, which is exactly the shape of claim a test should not
    // have been pinning.
    check("Claude Desktop defers too, and is not fronted either", defers("claude-desktop"))
    // Measured 2026-12-21 with the same probe. Codex was asserted the other way
    // here until then, untested.
    check("Codex defers", defers("codex"))
    check("so does the Antigravity CLI", defers("antigravity"))
    check("and Grok Build", defers("grok"))
    check("an override can front Codex anyway", !defers("codex", false))
    // Not probed, which is all these three say.
    check("Cursor is not listed", !defers("cursor"))
    check("nor VS Code", !defers("vscode"))
    check("nor LM Studio", !defers("lm-studio"))
    // The answer `scripts/facade-check.sh` depends on without saying so: its
    // token is issued to whatever name a developer's `import.json` named, which
    // is a faithful stand-in for every hand-minted one. An exception to
    // something the user asked for needs evidence, and an unknown client is the
    // absence of it.
    check("an unrecognised client does not defer, so the facade still applies", !defers("acme"))
    check("and neither does an empty name", !defers(""))
    // Exact and case-sensitive, because the input is a Keychain account written
    // from `client.id`. Leniency here should be a decision, not an accident.
    check("the match is case-sensitive", !defers("Claude-Code"))
    // The escape hatch, in both directions. It has to be per client: a profile
    // feeds several at once, so overriding there would move all of them.
    check("an override can front Claude Code anyway", !defers("claude-code", false))
    check("and can exempt a client the table has never heard of", defers("acme", true))
    check("no override falls back to the table", defers("claude-code", nil))
    // The table is keyed on the FAMILY, which is what lets Claude Code have
    // several config directories. Keyed on the id, every profile row but the
    // first would fall through to "does not defer" and be fronted with the
    // facade — the one thing Claude Code must not get, and a bug whose only
    // symptom is a listing that quietly shrank.
    check("a Claude Code profile defers, like the client it is", defers("claude-code@skitrust"))
    check("and its override is still its own", !defers("claude-code@skitrust", false))
    check("a profile of an unknown client still does not defer", !defers("acme@x"))
    check("nor does a bare separator", !defers("@skitrust"))

    print("\nClient ids: families and profiles")

    // The identity function on every id that exists today, which is what makes
    // this type free to add.
    for id in [
      "claude-code", "claude-desktop", "vscode", "cursor", "lm-studio", "windsurf", "codex",
      "antigravity",
    ] {
      check("'\(id)' is its own family", ClientIdentity.family(of: id) == id)
      check("and has no profile suffix", ClientIdentity.suffix(of: id) == nil)
    }
    check(
      "a profile id reduces to its client",
      ClientIdentity.family(of: "claude-code@skitrust") == "claude-code")
    check(
      "and carries its suffix", ClientIdentity.suffix(of: "claude-code@skitrust") == "skitrust")
    check("a trailing separator is not a suffix", ClientIdentity.suffix(of: "claude-code@") == nil)
    check("and the family survives it", ClientIdentity.family(of: "claude-code@") == "claude-code")
    check(
      "compose is the inverse",
      ClientIdentity.compose(family: "claude-code", suffix: "skitrust") == "claude-code@skitrust")
    // Profile.isValidName's rule, deliberately: the suffix lands in a Keychain
    // account and a defaults key, which is the same exposure a profile name has.
    check("a suffix is lowercase kebab", ClientIdentity.isValidSuffix("skitrust"))
    check("digits and dashes are fine", ClientIdentity.isValidSuffix("work-2"))
    check("uppercase is not", !ClientIdentity.isValidSuffix("Skitrust"))
    check("nor a leading dash", !ClientIdentity.isValidSuffix("-work"))
    check("nor empty", !ClientIdentity.isValidSuffix(""))
    check("nor a separator inside one", !ClientIdentity.isValidSuffix("a@b"))

    print("\nClaude Code: which config directories count")

    let home = URL(fileURLWithPath: "/Users/you")
    let defaultConfig = home.appendingPathComponent(".claude.json")

    func candidate(
      _ name: String, isDirectory: Bool = true, holdsConfig: Bool = true, detected: Bool = true
    ) -> ClaudeProfiles.Candidate {
      ClaudeProfiles.Candidate(
        url: home.appendingPathComponent(name), isDirectory: isDirectory,
        holdsConfig: holdsConfig, isAutoDetected: detected)
    }
    func ids(_ candidates: [ClaudeProfiles.Candidate], autoDetect: Bool = true) -> [String] {
      ClaudeProfiles.rows(from: candidates, autoDetect: autoDetect, excluding: defaultConfig)
        .map(\.id)
    }

    // The names that are actually in a home directory that has run Claude Code
    // and a few tools that rewrite its config. Every one of them begins
    // `.claude.` — a dot — and the filter is `.claude-`, with a dash.
    for name in [
      ".claude.json", ".claude.json.backup", ".claude.json.bastion-backup",
      ".claude.json.armada-backup", ".claude.json.cupertino-backup", ".claude",
    ] {
      check("'\(name)' is not a profile directory", !ClaudeProfiles.isCandidateName(name))
    }
    check("'.claude-skitrust' is", ClaudeProfiles.isCandidateName(".claude-skitrust"))
    check("uppercase is not a profile directory", !ClaudeProfiles.isCandidateName(".claude-Work"))
    check("nor a bare dash", !ClaudeProfiles.isCandidateName(".claude-"))

    check(
      "a detected directory with a config becomes a row",
      ids([candidate(".claude-skitrust")]) == ["claude-code@skitrust"])
    // A `~/.claude-old` left by a `mv` would otherwise become a client whose
    // Configure writes a file no Claude Code will ever read.
    check(
      "a detected directory with no config does not",
      ids([candidate(".claude-old", holdsConfig: false)]).isEmpty)
    check(
      "and neither does a file that happens to be named like one",
      ids([candidate(".claude-old", isDirectory: false)]).isEmpty)
    // The user asked for this one by name, so "not configured" is the honest
    // answer rather than a reason to hide it.
    check(
      "an explicitly named directory with no config still counts",
      ids([candidate(".claude-fresh", holdsConfig: false, detected: false)])
        == ["claude-code@fresh"])
    check(
      "but an explicit one that is not a directory never does",
      ids([candidate(".claude-fresh", isDirectory: false, detected: false)]).isEmpty)

    // The trap this whole file exists for. `~/.claude/.claude.json` EXISTS —
    // a few hundred bytes of first-run bookkeeping with no `mcpServers` — so a
    // rule that only asked "is there a config here" would hand the default
    // profile a second, permanently-empty row beside its real one.
    check(
      "the default config directory is never a second row",
      ids([candidate(".claude", detected: false)]).isEmpty)
    check(
      "and neither is the default config file's own directory by another spelling",
      ids([
        ClaudeProfiles.Candidate(
          url: home.appendingPathComponent("./.claude"), isDirectory: true, holdsConfig: true,
          isAutoDetected: false)
      ]).isEmpty)

    check(
      "the toggle suppresses detected rows",
      ids([candidate(".claude-skitrust")], autoDetect: false).isEmpty)
    check(
      "and never suppresses an explicit one",
      ids([candidate(".claude-work", detected: false)], autoDetect: false)
        == ["claude-code@work"])

    // One directory reached twice — found by the scan and also named by hand —
    // is one row. Two rows over one file would mean two gateway tokens
    // overwriting each other in it.
    check(
      "a directory reached by both routes appears once",
      ids([candidate(".claude-skitrust"), candidate(".claude-skitrust", detected: false)])
        == ["claude-code@skitrust"])
    check(
      "detected rows sort, and explicit rows keep their order",
      ids([
        candidate(".claude-zeta"), candidate(".claude-alpha"),
        candidate(".claude-work", detected: false), candidate(".claude-team", detected: false),
      ]) == [
        "claude-code@alpha", "claude-code@zeta", "claude-code@work", "claude-code@team",
      ])

    // An arbitrary path is the real case: CLAUDE_CONFIG_DIR points wherever it
    // likes, and a second field asking for the name the path already carries is
    // a field somebody fills in wrong.
    check(
      "an explicit path outside the home folder takes its name from the path",
      ClaudeProfiles.suffix(
        forExplicitDirectory: URL(fileURLWithPath: "/Volumes/Work/Claude Config"))
        == "claude-config"
    )
    check(
      "a dotted name loses its dot",
      ClaudeProfiles.suffix(forExplicitDirectory: URL(fileURLWithPath: "/tmp/.work")) == "work")
    check(
      "and a name with nothing usable in it is refused",
      ClaudeProfiles.suffix(forExplicitDirectory: URL(fileURLWithPath: "/tmp/---")) == nil)

    // Adoption: which config files `rewire` may keep current by itself.
    //
    // A throwaway domain rather than the real one, and removed straight after.
    // The pair takes its defaults as an argument precisely so this is possible
    // without a launched app.
    let suite = "io.mgcrea.bastion.unit-check.adoption"
    if let scratch = UserDefaults(suiteName: suite) {
      scratch.removePersistentDomain(forName: suite)
      check("nothing is adopted to begin with", ClaudeProfiles.adopted(scratch).isEmpty)
      ClaudeProfiles.adopt("claude-code@skitrust", scratch)
      check(
        "writing a profile's config adopts it",
        ClaudeProfiles.adopted(scratch) == ["claude-code@skitrust"])
      ClaudeProfiles.adopt("claude-code@skitrust", scratch)
      check("and adopting twice is not two entries", ClaudeProfiles.adopted(scratch).count == 1)
      // The default row, and every other client, has no suffix. Recording them
      // would be a list that grows forever and gates nothing.
      ClaudeProfiles.adopt("claude-code", scratch)
      ClaudeProfiles.adopt("cursor", scratch)
      check(
        "a client with one config file is never recorded",
        ClaudeProfiles.adopted(scratch) == ["claude-code@skitrust"])
      // The gate `rewire` applies, spelled out here so the rule is pinned even
      // though the loop itself lives behind AppKit.
      func rewires(_ id: String, _ defaults: UserDefaults) -> Bool {
        ClientIdentity.suffix(of: id) == nil || ClaudeProfiles.adopted(defaults).contains(id)
      }
      check(
        "the default Claude Code row is rewired as it always was", rewires("claude-code", scratch))
      check("and so is every other client", rewires("codex", scratch))
      check("an adopted profile is rewired too", rewires("claude-code@skitrust", scratch))
      // The whole point: a file populated by hand looks wired and is still left
      // alone until somebody presses Configure on it.
      check("a profile Bastion has not written is not", !rewires("claude-code@work", scratch))
      scratch.removePersistentDomain(forName: suite)
    } else {
      check("a scratch defaults domain is available", false)
    }

    print("\nTool facade: routing")

    func route(_ method: String, _ params: [String: Any]?) -> ToolFacade.Routing {
      ToolFacade.route(
        method: method, params: params, catalog: tools, displayName: "App Store Connect",
        summary: "Apple's store.")
    }

    check("tools/list is answered, never forwarded", route("tools/list", nil) != .passThrough)
    check("initialize is none of its business", route("initialize", nil) == .passThrough)
    check(
      "resources/read is none of its business",
      route("resources/read", ["uri": "x"]) == .passThrough)
    // The rule that keeps a live session working when the toggle moves: a
    // client inside the 60s ttlMs is still calling real names.
    check(
      "a real tool name passes straight through",
      route("tools/call", ["name": "list_apps"]) == .passThrough)
    check(
      "handles() agrees, so the tools is never fetched for it",
      !ToolFacade.handles(method: "tools/call", params: ["name": "list_apps"]))
    check("handles() claims tools/list", ToolFacade.handles(method: "tools/list", params: nil))
    check(
      "handles() claims the facade's own tools",
      ToolFacade.handles(method: "tools/call", params: ["name": ToolFacade.callName]))

    // The unwrap is the single most important behaviour here: everything that
    // makes an in-gateway facade better than a bought one — the audit row, the
    // write gate, CallCapture's secret rules — reads the name it produces.
    let dispatched = route(
      "tools/call",
      ["name": ToolFacade.callName, "arguments": ["name": "list_apps", "arguments": ["limit": 5]]])
    check(
      "a dispatch is a rewrite, not an answer",
      dispatched == .rewrite(["name": "list_apps", "arguments": ["limit": 5]]))
    if case .rewrite(let rewritten) = dispatched {
      check("the rewrite names the REAL tool", rewritten["name"] as? String == "list_apps")
      check(
        "and carries the inner arguments verbatim",
        (rewritten["arguments"] as? [String: Any])?["limit"] as? Int == 5)
    } else {
      check("the rewrite names the REAL tool", false)
      check("and carries the inner arguments verbatim", false)
    }
    // A tool taking no arguments is a legal call, not a malformed one.
    check(
      "missing arguments become an empty object",
      route("tools/call", ["name": ToolFacade.callName, "arguments": ["name": "list_apps"]])
        == .rewrite(["name": "list_apps", "arguments": [:]]))
    check(
      "a dispatch with no name is refused, not forwarded",
      route("tools/call", ["name": ToolFacade.callName, "arguments": [:]]) != .passThrough)

    // A name the model invented. Answered with near misses rather than
    // forwarded, because the server would return a protocol error a model
    // cannot act on.
    let invented = route(
      "tools/call", ["name": ToolFacade.callName, "arguments": ["name": "list_appz"]])
    check("an invented name is never dispatched", invented != .passThrough)
    if case .answer(let result) = invented {
      check("it is marked an error", result["isError"] as? Bool == true)
      let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
      check("and suggests the real one", text.contains("list_apps"))
    } else {
      check("it is marked an error", false)
      check("and suggests the real one", false)
    }

    print("\nTool facade: the write gate still decides what is visible")

    // The tools handed to `route` is already gated, which is where this rule
    // lives — but the dispatcher has to refuse a hidden name too, or a model
    // holding one from an earlier turn would walk straight past the gate.
    let gated = WriteGate.visibleTools(
      in: tools, declared: [], annotated: WriteGate.annotatedWriteTools(in: tools),
      allowWrites: false)
    check(
      "the write tool is out of the catalog",
      !gated.contains { $0["name"] as? String == "update_app" })
    check(
      "so it is out of the index",
      !ToolFacade.searchText(catalog: gated, query: "").contains("update_app"))
    check(
      "and the dispatcher will not reach it",
      ToolFacade.route(
        method: "tools/call",
        params: ["name": ToolFacade.callName, "arguments": ["name": "update_app"]],
        catalog: gated, displayName: "App Store Connect", summary: "Apple's store.")
        != .rewrite(["name": "update_app", "arguments": [:]]))
    check(
      "with writes on, and nothing classified, it is reachable again",
      ToolFacade.route(
        method: "tools/call",
        params: ["name": ToolFacade.callName, "arguments": ["name": "update_app"]],
        catalog: tools, displayName: "App Store Connect", summary: "Apple's store.")
        == .rewrite(["name": "update_app", "arguments": [:]]))

    print("\nTool facade: the writes get their own dispatcher")

    // The one real cost of the facade is that the HOST's per-tool approval
    // collapses into one rule. This does not give per-tool rules back; it gives
    // back the boundary they were mostly protecting, and Bastion ENFORCES it
    // rather than annotating it — which is the only reason allowlisting
    // `bastion_call_tool` is safe to do.
    let writes = WriteGate.annotatedWriteTools(in: tools)
    check("the fixture classifies exactly one write", writes == ["update_app"])
    check(
      "the manifest's writes are ORed with the annotations, within the listing",
      WriteGate.knownWriteTools(declared: ["list_apps", "gone"], in: tools)
        == ["list_apps", "update_app"])
    check(
      "and a server that classifies nothing gets no writes",
      WriteGate.knownWriteTools(declared: [], in: tools.filter { $0["annotations"] == nil })
        .isEmpty)

    func viaFacade(_ dispatcher: String, _ tool: String) -> ToolFacade.Routing {
      ToolFacade.route(
        method: "tools/call",
        params: ["name": dispatcher, "arguments": ["name": tool]],
        catalog: tools, writeTools: writes, displayName: "App Store Connect",
        summary: "Apple's store.")
    }

    check(
      "the read dispatcher refuses a known write",
      viaFacade(ToolFacade.callName, "update_app")
        != .rewrite(["name": "update_app", "arguments": [:]]))
    if case .answer(let refusal) = viaFacade(ToolFacade.callName, "update_app") {
      check("and marks it an error", refusal["isError"] as? Bool == true)
      // A refusal a model cannot act on costs a whole turn, so it has to name
      // the way through rather than only the way blocked.
      let text = String(describing: refusal)
      check("and names the dispatcher that will run it", text.contains(ToolFacade.callWriteName))
    } else {
      check("the read dispatcher answers rather than forwards", false)
      check("and names the dispatcher that will run it", false)
    }
    check(
      "the write dispatcher runs it",
      viaFacade(ToolFacade.callWriteName, "update_app")
        == .rewrite(["name": "update_app", "arguments": [:]]))
    // Disjoint in both directions. The value of "the read dispatcher cannot run
    // a write" is that nothing downstream has to check it a second time, and
    // that only holds if the two never overlap.
    check(
      "and refuses a read, so the two stay disjoint",
      viaFacade(ToolFacade.callWriteName, "list_apps")
        != .rewrite(["name": "list_apps", "arguments": [:]]))
    check(
      "while the read dispatcher still runs reads",
      viaFacade(ToolFacade.callName, "list_apps")
        == .rewrite(["name": "list_apps", "arguments": [:]]))

    // The hints have to agree with the split. Describe and search both ended by
    // naming the read dispatcher whatever the tool was, so a model that did as
    // it was told was refused on its first write. Through `route`, because a
    // caller that drops the write set on the way is the same bug.
    func answered(_ tool: String, _ arguments: [String: Any], in catalog: [[String: Any]])
      -> String
    {
      let known = WriteGate.knownWriteTools(declared: [], in: catalog)
      guard
        case .answer(let result) = ToolFacade.route(
          method: "tools/call", params: ["name": tool, "arguments": arguments],
          catalog: catalog, writeTools: known, displayName: "App Store Connect",
          summary: "Apple's store.")
      else { return "" }
      return ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    }

    let describedWrite = answered(ToolFacade.describeName, ["name": "update_app"], in: tools)
    check(
      "describing a write names the write dispatcher",
      describedWrite.contains("Call it with \(ToolFacade.callWriteName):"))
    check(
      "and never the one that would refuse it",
      !describedWrite.contains(ToolFacade.callName))
    let describedRead = answered(ToolFacade.describeName, ["name": "list_apps"], in: tools)
    check(
      "describing a read names the read dispatcher",
      describedRead.contains("Call it with \(ToolFacade.callName):"))
    check("and only that one", !describedRead.contains(ToolFacade.callWriteName))

    let index = answered(ToolFacade.searchName, ["query": ""], in: tools)
    let rows = index.components(separatedBy: "\n")
    check(
      "a search row marks a write, after the name",
      rows.contains("update_app — \(ToolFacade.writeMark) Rename an app."))
    check(
      "and leaves a read alone",
      rows.contains("get_version — Read one version."))
    check(
      "the closing line names both dispatchers",
      rows.last?.contains(ToolFacade.callName) == true
        && rows.last?.contains(ToolFacade.callWriteName) == true)
    let reads = answered(ToolFacade.searchName, ["query": "version"], in: tools)
    check(
      "a result with no write in it names only the read dispatcher",
      reads.hasSuffix("run it with \(ToolFacade.callName).")
        && !reads.contains(ToolFacade.writeMark))
    let bareWrite: [[String: Any]] = [
      ["name": "wipe", "annotations": ["destructiveHint": true]]
    ]
    check(
      "a write with no description is still marked",
      answered(ToolFacade.searchName, ["query": ""], in: bareWrite)
        .hasPrefix("wipe — \(ToolFacade.writeMark)\n"))
    // A writes-off profile has no write dispatcher, so no hint may name one.
    check(
      "a gated catalog never mentions the write dispatcher",
      !answered(ToolFacade.searchName, ["query": ""], in: gated)
        .contains(ToolFacade.callWriteName))

    // Declared only where there is something to dispatch to. A server Bastion
    // cannot classify keeps the three it had rather than gaining a fourth that
    // would be a guess.
    let withWrites = ToolFacade.declarations(
      displayName: "App Store Connect", summary: "Apple's store.", toolCount: 85,
      hasWriteDispatcher: true)
    let withoutWrites = ToolFacade.declarations(
      displayName: "App Store Connect", summary: "Apple's store.", toolCount: 85)
    check("a classified server is served four tools", withWrites.count == 4)
    check("an unclassified one is served three", withoutWrites.count == 3)
    // The flag and the set have to agree, or `ServerDetail` quotes one shape
    // while the gateway serves the other — which is exactly the understatement
    // `Measurement.writeToolCount` was added to end.
    check(
      "the flag produces what the set produces",
      ToolFacade.declarations(
        displayName: "App Store Connect", summary: "Apple's store.", toolCount: 85,
        hasWriteDispatcher: true
      ).count
        == withWrites.count)
    check(
      "and the fourth declaration is not free",
      ToolFacade.declarationBytes(
        displayName: "App Store Connect", summary: "Apple's store.", toolCount: 85,
        hasWriteDispatcher: true)
        > ToolFacade.declarationBytes(
          displayName: "App Store Connect", summary: "Apple's store.", toolCount: 85))
    check(
      "the fourth is the write dispatcher",
      withWrites.last?["name"] as? String == ToolFacade.callWriteName)
    // The equality the three-tool case cannot assert: with a write dispatcher
    // in it, the declarations are exactly the names the router dispatches on.
    check(
      "and the four are exactly what the router dispatches on",
      Set(withWrites.compactMap { $0["name"] as? String }) == ToolFacade.names)
    // Honest in a direction the read dispatcher cannot be: this one reaches
    // only tools there is positive evidence about.
    check(
      "and says it is not read-only",
      ((withWrites.last?["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool) == false)
    check(
      "while the read dispatcher still claims nothing",
      withWrites.first(where: { $0["name"] as? String == ToolFacade.callName })?["annotations"]
        == nil)

    print("\nFrameWriter: one child's stdin, many connection threads")
    // Every client of a child writes to the same pipe. A write longer than
    // PIPE_BUF is not atomic, and `writeAll` loops on short writes, so two
    // large frames written at once splice into a line that is neither — and
    // both calls then hang until the deadline. The frames here are well past
    // the pipe's own buffer, so a writer without a lock interleaves.
    do {
      var fds: [Int32] = [0, 0]
      guard pipe(&fds) == 0 else { fatalError("pipe") }
      let (readEnd, writeEnd) = (fds[0], fds[1])
      let received = Mutex(Data())
      let drained = DispatchSemaphore(value: 0)
      onDedicatedThread("unit-check reader") {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
          let n = read(readEnd, &buffer, buffer.count)
          if n <= 0 { break }
          received.withLock { $0.append(contentsOf: buffer[0..<n]) }
        }
        drained.signal()
      }
      let writer = FrameWriter()
      let threads = 8
      let framesEach = 12
      let frameBytes = 200_000
      DispatchQueue.concurrentPerform(iterations: threads) { index in
        let letter = UInt8(ascii: "a") + UInt8(index)
        var frame = Data(repeating: letter, count: frameBytes)
        frame.append(UInt8(ascii: "\n"))
        for _ in 0..<framesEach { _ = writer.write(writeEnd, frame) }
      }
      close(writeEnd)
      drained.wait()
      close(readEnd)
      let lines = received.withLock { $0 }.split(separator: UInt8(ascii: "\n"))
      check("every frame arrives", lines.count == threads * framesEach)
      check(
        "and none is spliced with another",
        lines.allSatisfy { line in
          line.count == frameBytes && line.allSatisfy { $0 == line.first }
        })
    }

    print("\nDialect: a client cancelling its own request")
    // `notifications/cancelled` names the request by the id the CLIENT chose,
    // and the child only knows Bastion's. Forwarded as it came, a cancel did
    // nothing — or, on a young child whose ids happened to collide, cancelled
    // a different client's call.
    do {
      let cancel: [String: Any] = [
        "jsonrpc": "2.0", "method": "notifications/cancelled",
        "params": ["requestId": 7, "reason": "user pressed stop"],
      ]
      let pending: [(internalID: Int, client: String?, clientID: Any?)] = [
        (12, "editor-a", 7), (13, "editor-b", 7), (14, "editor-a", "7"),
      ]
      let mapped = Dialect.cancelForChild(cancel, from: "editor-a", pending: pending)
      check(
        "is rewritten to the internal id of that client's request",
        ((mapped?["params"] as? [String: Any])?["requestId"] as? Int) == 12)
      check(
        "and keeps its reason",
        ((mapped?["params"] as? [String: Any])?["reason"] as? String) == "user pressed stop")
      check(
        "never another client's request with the same id",
        ((Dialect.cancelForChild(cancel, from: "editor-b", pending: pending)?["params"]
          as? [String: Any])?["requestId"] as? Int) == 13)
      check(
        "a string id is not the number it spells",
        Dialect.cancelForChild(
          ["method": "notifications/cancelled", "params": ["requestId": "7"]],
          from: "editor-b", pending: pending) == nil)
      check(
        "a request that is no longer pending is not forwarded",
        Dialect.cancelForChild(cancel, from: "editor-c", pending: pending) == nil)
      // Two sessions of one editor share its name, and both are free to have
      // a request 7 in flight. Which one the user stopped is unknowable here,
      // so neither is cancelled rather than possibly the wrong one.
      check(
        "an id two sessions of one client both have pending is not guessed at",
        Dialect.cancelForChild(
          cancel, from: "editor-a", pending: pending + [(15, "editor-a", 7)]) == nil)
    }

    print("\nLineFramer: newline-delimited frames off a pipe")
    // Reads come back with no regard for line boundaries. The framer used to
    // rescan everything it held on every read, so a 30 MB tool result arriving
    // 64 KB at a time cost seconds of CPU on the reader every other client of
    // that child waits behind.
    do {
      var framer = LineFramer()
      check("a partial frame yields nothing yet", framer.feed(Array(#"{"id":1,"#.utf8)).isEmpty)
      let closed = framer.feed(Array(#""ok":true}"#.utf8) + [10] + Array(#"{"id":2}"#.utf8))
      check(
        "the frame it straddled arrives whole, once its newline does",
        closed.map { String(decoding: $0, as: UTF8.self) } == [#"{"id":1,"ok":true}"#])
      let next = framer.feed([10, 10] + Array(#"{"id":3}"#.utf8) + [10])
      check(
        "and so does the one after it, with blank lines skipped",
        next.map { String(decoding: $0, as: UTF8.self) } == [#"{"id":2}"#, #"{"id":3}"#])

      var big = LineFramer()
      let chunk = [UInt8](repeating: UInt8(ascii: "a"), count: 64 * 1024)
      var lines: [Data] = []
      for _ in 0..<160 { lines += big.feed(chunk) }
      lines += big.feed([10])
      check(
        "a 10 MB frame fed 64 KB at a time is one line",
        lines.count == 1 && lines[0].count == 160 * 64 * 1024)

      var capped = LineFramer(limit: 1024)
      _ = capped.feed([UInt8](repeating: 1, count: 2048))
      let after = capped.feed(Array("tail".utf8) + [10] + Array(#"{"id":4}"#.utf8) + [10])
      check(
        "past its limit with no newline it drops what it held, and frames again after",
        after.last.map { String(decoding: $0, as: UTF8.self) } == #"{"id":4}"#)
    }

    do {
      // stderr is framed too, so a credential split across two reads is
      // redacted as the one line it is. What is left at EOF, with no final
      // newline, is still a line somebody printed.
      var stderr = LineFramer()
      _ = stderr.feed(Array("token=abc".utf8))
      _ = stderr.feed(Array("def".utf8))
      check(
        "what is held at EOF comes back as one line", stderr.flush() == Data("token=abcdef".utf8))
      check("and only once", stderr.flush() == nil)
    }

    print("\nStoreFile: a file that is there and cannot be read")
    // Every store used to read "would not decode" as "no file": an empty list,
    // which the next save then wrote over the original. One hand-edit typo, or
    // a downgrade meeting a field it does not know, cost every profile — and
    // for skills.json the launch reconcile unlinked every skill first.
    do {
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("bastion-storefile-\(UUID().uuidString)", isDirectory: true)
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let file = folder.appendingPathComponent("profiles.json")

      if case .absent = StoreFile.load([String].self, from: file) {
        check("no file is absent, which is an empty store", true)
      } else {
        check("no file is absent, which is an empty store", false)
      }

      try? Data(#"["a","b"]"#.utf8).write(to: file)
      if case .decoded(let rows) = StoreFile.load([String].self, from: file) {
        check("a file that decodes is its rows", rows == ["a", "b"])
      } else {
        check("a file that decodes is its rows", false)
      }

      // A value this build's types do not accept — what a downgrade meeting a
      // newer enum case looks like. Not a trailing comma: JSONDecoder takes
      // those.
      let broken = Data(#"["a", 2]"#.utf8)
      try? broken.write(to: file)
      switch StoreFile.load([String].self, from: file) {
      case .unreadable(let problem):
        check("a file that does not decode is unreadable, not absent", true)
        check("and is left exactly as it was", (try? Data(contentsOf: file)) == broken)
        check(
          "with a copy kept beside it",
          problem.copy.flatMap { try? Data(contentsOf: $0) } == broken)
        check(
          "and the sentence names the file and the copy",
          problem.localizedDescription.contains("profiles.json")
            && problem.localizedDescription.contains(problem.copy?.lastPathComponent ?? "\u{0}"))
        if case .unreadable(let again) = StoreFile.load([String].self, from: file) {
          let copies = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count
          check(
            "a second launch keeps the same one copy", again.copy == problem.copy && copies == 2)
        } else {
          check("a second launch keeps the same one copy", false)
        }
      default:
        check("a file that does not decode is unreadable, not absent", false)
      }
    }

    print("\nRestartBackoff: a server that will not start")
    // The breaker lived on the instance, and the instance is replaced on every
    // request once its child is dead — so the count went back to zero each
    // time and a server that crashes on start was respawned on every request.
    // The table is the supervisor's, keyed by profile, and outlives instances.
    do {
      let backoff = RestartBackoff()
      let t0 = Date(timeIntervalSince1970: 1_000_000)
      check(
        "a profile that never failed is not held back", backoff.blockedUntil("p/s", now: t0) == nil)
      // One crash of a child that was serving is retried on the next request:
      // smoke.sh kills one with -9 and expects exactly that. A healthy child
      // clears the count at its handshake, so only a failure to come back up
      // is ever held back.
      backoff.failed("p/s", now: t0)
      check("the first failure is retried at once", backoff.blockedUntil("p/s", now: t0) == nil)
      backoff.failed("p/s", now: t0)
      check(
        "a second holds it for two seconds",
        backoff.blockedUntil("p/s", now: t0) == t0.addingTimeInterval(2))
      check(
        "and lets it go once they pass",
        backoff.blockedUntil("p/s", now: t0.addingTimeInterval(2.5)) == nil)
      for _ in 0..<10 { backoff.failed("p/s", now: t0) }
      check(
        "repeated failures back off to a ceiling of a minute",
        backoff.blockedUntil("p/s", now: t0) == t0.addingTimeInterval(60))
      check(
        "another profile is not held back by this one", backoff.blockedUntil("q/s", now: t0) == nil)
      backoff.succeeded("p/s")
      check("a successful start clears it", backoff.blockedUntil("p/s", now: t0) == nil)
    }

    print("\nChildTermination: a child that will not stop")
    // SIGTERM and nothing else: a child that ignores it, or is wedged, kept
    // running with the profile's credentials and nothing supervising it.
    func stubborn() -> Process {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      // `exec`, so the ignored SIGTERM is the sleep's own: one process, no
      // grandchild for the check to miss.
      process.arguments = ["-c", "trap '' TERM; exec /bin/sleep 30"]
      try? process.run()
      Thread.sleep(forTimeInterval: 0.2)
      return process
    }
    func gone(_ process: Process, within seconds: TimeInterval) -> Bool {
      let deadline = Date().addingTimeInterval(seconds)
      while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
      return !process.isRunning
    }
    do {
      let quitting = [stubborn(), stubborn()]
      ChildTermination.terminateAll(quitting, grace: 0.5)
      check(
        "at quit, every child is gone before the call returns",
        quitting.allSatisfy { !$0.isRunning } || quitting.allSatisfy { gone($0, within: 0.3) })
      let stopped = stubborn()
      ChildTermination.terminate(stopped, grace: 0.3)
      check("a stop escalates to SIGKILL after the grace", gone(stopped, within: 2))
      for process in quitting + [stopped] where process.isRunning {
        kill(process.processIdentifier, SIGKILL)
      }
    }

    reservedEnv()
    perMachineEnv()
    iCloudProbeArguments()
    keychainMigration()
    devImportDocument()
    configSyncEnvelope()
    configSyncMerge()
    syncProjection()
    serverApprovals()
    reviewFixes()
    skillChoiceVersion()
    appLaunchLedger()
    appCatalogCopy()

    print("\n\(checks - failures)/\(checks) passed")
    if failures > 0 {
      print("\(failures) failed")
      exit(1)
    }
  }

  // MARK: - What a closed app offers

  /// `AppCatalogCopy`: which requests a saved copy answers for a closed app, and which open it.
  static func appCatalogCopy() {
    print("\nAppCatalogCopy: answering for an app that is closed")
    let stamp = AppCatalogCopy.Stamp(
      bundleID: "io.example.carbone", endpoint: "http://127.0.0.1:8851/mcp", version: "1.2",
      build: "42")
    let copy = AppCatalogCopy(
      serverID: "carbone", stamp: stamp, savedAt: Date(timeIntervalSince1970: 1_000_000),
      handshake: [
        "protocolVersion": "2025-06-18",
        "capabilities": ["tools": [:], "resources": [:]],
        "serverInfo": ["name": "carbone", "version": "1.2"],
      ],
      lists: [
        "tools/list": ["tools": [["name": "a"], ["name": "b"]]],
        "resources/list": ["resources": []],
      ],
      unimplemented: ["resources/templates/list"])

    check(
      "a legacy initialize, a modern discover and ping may be answered from it",
      AppCatalogCopy.mayAnswer(method: "initialize", params: nil, modern: false)
        && AppCatalogCopy.mayAnswer(method: "server/discover", params: nil, modern: true)
        && AppCatalogCopy.mayAnswer(method: "ping", params: nil, modern: true))
    check(
      "but not the other era's handshake, which the copy would not be asked for",
      !AppCatalogCopy.mayAnswer(method: "initialize", params: nil, modern: true)
        && !AppCatalogCopy.mayAnswer(method: "server/discover", params: nil, modern: false))
    check(
      "a call, a read and a prompt may not",
      !["tools/call", "resources/read", "prompts/get", "completion/complete"].contains {
        AppCatalogCopy.mayAnswer(method: $0, params: nil, modern: false)
      })
    check(
      "notifications/initialized is Bastion's own to answer, not the copy's",
      !AppCatalogCopy.mayAnswer(method: "notifications/initialized", params: nil, modern: false))
    check(
      "every list and ping it may answer, it does answer, never sending them to the app",
      ["tools/list", "resources/list", "resources/templates/list", "prompts/list", "ping"]
        .allSatisfy { method in
          guard AppCatalogCopy.mayAnswer(method: method, params: nil, modern: true) else {
            return false
          }
          if case .miss = copy.answer(method: method, params: nil) { return false }
          return true
        })
    check(
      "a list asking for a later page goes to the app",
      !AppCatalogCopy.mayAnswer(method: "tools/list", params: ["cursor": "2"], modern: true)
        && {
          if case .miss = copy.answer(method: "tools/list", params: ["cursor": "2"]) {
            true
          } else {
            false
          }
        }())
    check(
      "the whole tool list is answered",
      {
        guard case .result(let result) = copy.answer(method: "tools/list", params: [:]) else {
          return false
        }
        return (result["tools"] as? [[String: Any]])?.count == 2 && result["nextCursor"] == nil
      }())
    check(
      "a list the handshake does not declare is method not found, not a reason to open the app",
      {
        if case .methodNotFound = copy.answer(method: "prompts/list", params: nil) {
          true
        } else {
          false
        }
      }())
    check(
      "and so is a declared one the app answered -32601 to",
      {
        if case .methodNotFound = copy.answer(method: "resources/templates/list", params: nil) {
          true
        } else {
          false
        }
      }())
    check(
      "a declared list the copy does not hold goes to the app",
      {
        let without = AppCatalogCopy(
          serverID: "carbone", stamp: stamp, savedAt: copy.savedAt, handshake: copy.handshake,
          lists: [:], unimplemented: [])
        if case .miss = without.answer(method: "tools/list", params: nil) { return true }
        return false
      }())
    check(
      "the lists worth saving are the declared ones",
      AppCatalogCopy.declaredLists(in: copy.handshake)
        == ["resources/list", "resources/templates/list", "tools/list"])
    check(
      "it survives a round trip through its file",
      {
        let data = try? JSONSerialization.data(withJSONObject: copy.json)
        guard let data,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let back = AppCatalogCopy(json: object)
        else { return false }
        return back.stamp == stamp && back.tools.count == 2
          && back.unimplemented == ["resources/templates/list"] && back.serverID == "carbone"
      }())
    check(
      "a live list replaces the saved one",
      copy.replacing("tools/list", with: ["tools": [["name": "c"]]])?.tools.count == 1)
    check(
      "the same list again changes nothing, so nothing is written",
      copy.replacing("tools/list", with: ["tools": [["name": "a"], ["name": "b"]]]) == nil)
    check(
      "and neither does a page, or a list the handshake does not declare",
      copy.replacing("tools/list", with: ["tools": [], "nextCursor": "2"]) == nil
        && copy.replacing("prompts/list", with: ["prompts": []]) == nil)
    check(
      "another build of the app is another stamp",
      stamp
        != AppCatalogCopy.Stamp(
          bundleID: stamp.bundleID, endpoint: stamp.endpoint, version: "1.2", build: "43"))
    check(
      "and another address is too",
      stamp
        != AppCatalogCopy.Stamp(
          bundleID: stamp.bundleID, endpoint: "http://127.0.0.1:8852/mcp", version: "1.2",
          build: "42"))
    check(
      "the version is read from the app's Info.plist as it is on disk",
      {
        let app = FileManager.default.temporaryDirectory
          .appendingPathComponent("unit-\(UUID().uuidString).app")
        let contents = app.appendingPathComponent("Contents")
        defer { try? FileManager.default.removeItem(at: app) }
        func write(_ build: String) {
          try? FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
          let plist: [String: Any] = [
            "CFBundleShortVersionString": "1.2", "CFBundleVersion": build,
          ]
          let data = try? PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
          try? data?.write(to: contents.appendingPathComponent("Info.plist"))
        }
        write("42")
        let before = AppCatalogCopy.versions(ofAppAt: app)
        write("43")
        let after = AppCatalogCopy.versions(ofAppAt: app)
        return before?.build == "42" && after?.build == "43"
          && AppCatalogCopy.versions(ofAppAt: app.appendingPathComponent("missing")) == nil
      }())

    // The probe, against a loopback port this check holds and then lets go.
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    let listener = socket(AF_INET, SOCK_STREAM, 0)
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, length) == 0 && listen(listener, 4) == 0
          && getsockname(listener, $0, &length) == 0
      }
    }
    let port = Int(UInt16(bigEndian: address.sin_port))
    let url = URL(string: "http://127.0.0.1:\(port)/mcp")!
    check("the probe finds a server listening", bound && LoopbackProbe.accepts(url))
    close(listener)
    check("and finds nothing once it has gone", !LoopbackProbe.accepts(url))
  }

  // MARK: - Opening the app behind a loopback server

  /// `AppLaunchLedger`: one launch per app, whoever asks, and no launch storm.
  static func appLaunchLedger() {
    print("\nAppLaunchLedger: when Bastion opens the app behind a loopback server")
    let app = "io.example.carbone"
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let window = AppLaunchLedger.readyWindow
    var ledger = AppLaunchLedger()

    check(
      "an app that is not running is opened",
      ledger.decide(bundleID: app, now: t0, running: false, launchedAt: nil)
        == .launch(until: t0.addingTimeInterval(window)))
    // The second profile, or the second server the app serves, asking a moment later and
    // before NSRunningApplication has caught up.
    check(
      "a second request while it opens waits for the same launch",
      ledger.decide(bundleID: app, now: t0.addingTimeInterval(1), running: false, launchedAt: nil)
        == .wait(until: t0.addingTimeInterval(window)))
    check(
      "and so does one that sees it running",
      ledger.decide(bundleID: app, now: t0.addingTimeInterval(2), running: true, launchedAt: t0)
        == .wait(until: t0.addingTimeInterval(window)))
    check(
      "another app is decided on its own",
      ledger.decide(bundleID: "io.example.other", now: t0, running: false, launchedAt: nil)
        == .launch(until: t0.addingTimeInterval(window)))

    ledger.failed(bundleID: app, now: t0.addingTimeInterval(window))
    let cooled = t0.addingTimeInterval(window + AppLaunchLedger.cooldown)
    check(
      "one that never answered is not opened again during the cooldown",
      ledger.decide(
        bundleID: app, now: t0.addingTimeInterval(window + 5), running: false, launchedAt: nil)
        == .coolingDown(until: cooled))
    check(
      "and is, once the cooldown is over",
      ledger.decide(bundleID: app, now: cooled, running: false, launchedAt: nil)
        == .launch(until: cooled.addingTimeInterval(window)))

    ledger.clear(bundleID: app)
    check(
      "running a while and not answering is not fixed by opening it",
      ledger.decide(
        bundleID: app, now: t0.addingTimeInterval(500), running: true,
        launchedAt: t0.addingTimeInterval(400)) == .notAnswering)
    check(
      "and running with no launch date reads the same way",
      ledger.decide(bundleID: app, now: t0.addingTimeInterval(500), running: true, launchedAt: nil)
        == .notAnswering)
    check(
      "opened by the person moments ago is waited for",
      ledger.decide(
        bundleID: app, now: t0.addingTimeInterval(500), running: true,
        launchedAt: t0.addingTimeInterval(495))
        == .wait(until: t0.addingTimeInterval(495 + window)))
    check(
      "a wait set before the clock went back is over, not hours long",
      {
        var skewed = AppLaunchLedger()
        _ = skewed.decide(bundleID: app, now: t0, running: false, launchedAt: nil)
        // The clock now reads an hour earlier than when the launch was recorded.
        let earlier = t0.addingTimeInterval(-3600)
        return skewed.decide(bundleID: app, now: earlier, running: false, launchedAt: nil)
          == .launch(until: earlier.addingTimeInterval(window))
      }())
    check(
      "and so is a cooldown",
      {
        var skewed = AppLaunchLedger()
        skewed.failed(bundleID: app, now: t0)
        let earlier = t0.addingTimeInterval(-3600)
        return skewed.decide(bundleID: app, now: earlier, running: false, launchedAt: nil)
          == .launch(until: earlier.addingTimeInterval(window))
      }())
    check(
      "once it answered, it quitting later opens it again",
      {
        var fresh = AppLaunchLedger()
        _ = fresh.decide(bundleID: app, now: t0, running: false, launchedAt: nil)
        fresh.clear(bundleID: app)
        return fresh.decide(
          bundleID: app, now: t0.addingTimeInterval(3), running: false, launchedAt: nil)
          == .launch(until: t0.addingTimeInterval(3 + window))
      }())
  }

  // MARK: - Reserved environment names

  /// The names no custom server may declare, because each one changes what
  /// code a child runs. See `ReservedEnv`.
  static func reservedEnv() {
    print("\nReserved environment names")
    check("PATH is reserved", ReservedEnv.isReserved("PATH"))
    check("HOME is reserved", ReservedEnv.isReserved("HOME"))
    check("NODE_OPTIONS is reserved", ReservedEnv.isReserved("NODE_OPTIONS"))
    check("NODE_EXTRA_CA_CERTS is reserved", ReservedEnv.isReserved("NODE_EXTRA_CA_CERTS"))
    check("NPM_CONFIG_USERCONFIG is reserved", ReservedEnv.isReserved("NPM_CONFIG_USERCONFIG"))
    check("DYLD_INSERT_LIBRARIES is reserved", ReservedEnv.isReserved("DYLD_INSERT_LIBRARIES"))
    check("XDG_CONFIG_HOME is reserved", ReservedEnv.isReserved("XDG_CONFIG_HOME"))
    check(
      "a lower-case npm_config_ name is reserved",
      ReservedEnv.isReserved("npm_config_script_shell"))
    check("a lower-case node_options is reserved", ReservedEnv.isReserved("node_options"))
    check("PATHFINDER_TOKEN is not", !ReservedEnv.isReserved("PATHFINDER_TOKEN"))
    check("HOMEASSISTANT_URL is not", !ReservedEnv.isReserved("HOMEASSISTANT_URL"))
    check("NPM_TOKEN is not", !ReservedEnv.isReserved("NPM_TOKEN"))
    check("NODE alone is not", !ReservedEnv.isReserved("NODE"))
    check(
      "firstReserved finds the first in order",
      ReservedEnv.firstReserved(in: ["A_TOKEN", "NODE_OPTIONS", "PATH"]) == "NODE_OPTIONS")
    check(
      "firstReserved is nil for a clean list",
      ReservedEnv.firstReserved(in: ["A", "B_C"]) == nil)
    let custom = ReservedEnv.admit(
      ["A": "1", "PATH": "/tmp", "NODE_OPTIONS": "x"], declaredByCatalog: false)
    check("a custom server keeps its own names", custom.admitted == ["A": "1"])
    check("and names what it skipped, sorted", custom.skipped == ["NODE_OPTIONS", "PATH"])
    let catalog = ReservedEnv.admit(
      ["NPM_CONFIG_USERCONFIG": "/x/.npmrc"], declaredByCatalog: true)
    check(
      "a catalog-declared reserved name is admitted",
      catalog.admitted["NPM_CONFIG_USERCONFIG"] == "/x/.npmrc")
    check("and nothing is skipped for the catalog", catalog.skipped.isEmpty)
    check(
      "a custom server's write gate cannot be a reserved name",
      !ReservedEnv.admitsGate("NODE_TLS_REJECT_UNAUTHORIZED", declaredByCatalog: false))
    check(
      "an ordinary custom write gate is admitted",
      ReservedEnv.admitsGate("CHECK_ALLOW_WRITES", declaredByCatalog: false))
    check(
      "a catalog write gate is admitted whatever its name",
      ReservedEnv.admitsGate("XDG_ANYTHING", declaredByCatalog: true))
    let notice = ReservedEnv.skipNotice(server: "checkhand", skipped: ["NODE_OPTIONS"])
    check(
      "the skip notice names the server and the variable",
      notice.contains("'checkhand'") && notice.contains("NODE_OPTIONS"))
    check(
      "and does not blame a hand edit the user may never have made",
      notice.contains("saved by an earlier version of Bastion, or edited by hand"))
  }

  // MARK: - Per-Mac catalog variables

  /// The variables whose values belong to one Mac: a path, a launch argument,
  /// something naming code. iCloud sync leaves them out, so a value set on one
  /// Mac never chooses code on another.
  static func perMachineEnv() {
    print("\nPer-Mac catalog variables")
    func server(_ id: String) -> BastionServer? { ServerCatalog.all.first { $0.id == id } }
    check("npm's NPM_BIN is per-Mac", server("npm")?.perMachineEnv.contains("NPM_BIN") == true)
    check(
      "npm's NPM_CONFIG_USERCONFIG is per-Mac, through stateEnv",
      server("npm")?.perMachineEnv.contains("NPM_CONFIG_USERCONFIG") == true)
    check(
      "npm's NPM_REGISTRY is not",
      server("npm")?.perMachineEnv.contains("NPM_REGISTRY") == false)
    check(
      "iOS Device's launch arguments are per-Mac",
      server("ios-device")?.perMachineEnv.contains("IOS_DEVICE_LAUNCH_ARGS") == true)
    check(
      "App Store Connect's .p8 path is per-Mac",
      server("appstore-connect")?.perMachineEnv.contains("APP_STORE_CONNECT_P8_PATH") == true)
    check(
      "Reddit's redirect URI follows the sync",
      server("reddit")?.perMachineEnv.contains("REDDIT_REDIRECT_URI") == false)
    check(
      "every reserved name in the catalog is per-Mac",
      ServerCatalog.all.allSatisfy { s in
        s.env.filter { ReservedEnv.isReserved($0.name) }.allSatisfy {
          s.perMachineEnv.contains($0.name)
        }
      })
  }

  // MARK: - The iCloud probe's switch

  /// The probe exits the app, so only a launch argument may turn it on: a
  /// persisted default would make every launch of a shipped build a probe.
  static func iCloudProbeArguments() {
    print("\nThe iCloud probe is a launch argument only")
    check("YES asks for it", ICloudProbe.requests("iCloudProbe", in: ["iCloudProbe": "YES"]))
    check("a Bool true asks for it", ICloudProbe.requests("iCloudProbe", in: ["iCloudProbe": true]))
    check("NO does not", !ICloudProbe.requests("iCloudProbe", in: ["iCloudProbe": "NO"]))
    check("absent does not", !ICloudProbe.requests("iCloudProbe", in: [:]))
    UserDefaults.standard.set(true, forKey: "iCloudProbe")
    UserDefaults.standard.set(true, forKey: "iCloudProbeClean")
    check("a persisted default is never read", !ICloudProbe.isRequested)
    UserDefaults.standard.removeObject(forKey: "iCloudProbe")
    UserDefaults.standard.removeObject(forKey: "iCloudProbeClean")
  }

  // MARK: - Keychain migration

  /// What moves from the login keychain to the data protection keychain, and
  /// when the move counts as done. The keychain calls themselves are proven by
  /// `make keychain-selftest` on the signed build.
  static func keychainMigration() {
    print("\nKeychain migration decisions")
    let steps = KeychainMigration.plan(legacy: ["b", "a", "c"], modern: ["c"])
    check(
      "an account only in the login keychain moves",
      steps.contains(.init(account: "a", action: .move)))
    check(
      "an account in both drops the login copy, the modern one wins",
      steps.contains(.init(account: "c", action: .dropStale)))
    check("one step per legacy account, sorted", steps.map(\.account) == ["a", "b", "c"])
    check(
      "nothing to do when the login keychain is empty",
      KeychainMigration.plan(legacy: [], modern: ["x"]).isEmpty)
    check(
      "complete when every scope is empty",
      KeychainMigration.isComplete(leftover: ["profile": [], "oauth": []]))
    check(
      "not complete while one item could not be read",
      !KeychainMigration.isComplete(leftover: ["profile": [], "oauth": ["p/s/oauth"]]))
    check(
      "the union lists a name in both keychains once",
      KeychainMigration.union(modern: ["a", "c"], legacy: ["c", "b"]) == ["a", "b", "c"])
    check(
      "a refused read is a leftover, so the marker waits",
      KeychainMigration.leftovers(after: [
        "profile": [.moved("a"), .refused("b")], "oauth": [.dropped("c")],
      ]) == ["profile": ["b"], "oauth": []])
    let unlisted = KeychainMigration.leftovers(after: ["profile": [.listingRefused]])
    check("a scope whose listing failed is left over", unlisted["profile"]?.isEmpty == false)
    check(
      "so the marker waits rather than ending the fallback",
      !KeychainMigration.isComplete(leftover: unlisted))
  }

  // MARK: - The Debug build's import document

  /// What the Release build's export writes and `DevSeed` reads: one type, so
  /// the two cannot drift.
  static func devImportDocument() {
    print("\nThe Debug build's import document")
    let doc = DevImportDocument.export(
      profiles: [
        .init(name: "prod", server: "shopify", allowWrites: true, values: ["SHOPIFY_TOKEN": "x"])
      ],
      gatewayTokens: ["claude-code": "t1", "dev": "t2"])
    check(
      "profiles are carried with their values",
      doc.profiles.first?.values["SHOPIFY_TOKEN"] == "x")
    check(
      "the Debug build's own dev token is left alone", doc.gatewayTokens == ["claude-code": "t1"])
    check(
      "it decodes as DevSeed reads it",
      (try? JSONDecoder().decode(DevImportDocument.self, from: JSONEncoder().encode(doc)))?
        .profiles.count == 1)
    let missing = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("no-such-\(UUID().uuidString)")
    check(
      "no destination where there is no Debug build",
      DevImportDocument.destination(debugSupport: missing) == nil)
    check(
      "import.json inside it when there is one",
      DevImportDocument.destination(debugSupport: URL(fileURLWithPath: NSTemporaryDirectory()))?
        .lastPathComponent == "import.json")
  }

  // MARK: - Config sync: keys and envelopes

  static func configSyncEnvelope() {
    print("\nConfig sync: keys and envelopes")
    let long = String(repeating: "a-very-long-profile-name/", count: 6) + "server"
    let key = ConfigSync.key(.profile, id: long)
    check("a key fits the 64-byte limit however long the id", key.utf8.count <= 64)
    check("a key is stable", key == ConfigSync.key(.profile, id: long))
    check(
      "kinds do not share keys",
      ConfigSync.key(.server, id: "x") != ConfigSync.key(.profile, id: "x"))
    check("a sync key is recognised", ConfigSync.isSyncKey(key))
    check("the probe's key is not a sync key", !ConfigSync.isSyncKey("bastion.icloud-probe"))
    check("a kind with a short hash is not a sync key", !ConfigSync.isSyncKey("profile/abc"))
    let at = ConfigSync.timestamp(Date(timeIntervalSince1970: 1_800_000_000.123))
    check("timestamps keep milliseconds", at.hasSuffix(".123Z"))
    check("a timestamp reads back", ConfigSync.date(at).map(ConfigSync.timestamp) == at)
    check(
      "a later time wins",
      ConfigSync.wins(
        (at: "2026-11-02T10:00:01.000Z", from: "A"),
        over: (at: "2026-11-02T10:00:00.000Z", from: "Z")
      ))
    check(
      "a tie goes to the higher Mac name, on every Mac",
      ConfigSync.wins((at: at, from: "Mac B"), over: (at: at, from: "Mac A"))
        && !ConfigSync.wins((at: at, from: "Mac A"), over: (at: at, from: "Mac B")))
    check("nothing beats itself", !ConfigSync.wins((at: at, from: "A"), over: (at: at, from: "A")))
    let value = try? JSONValue(encoding: ["b": 1, "a": 2])
    check(
      "JSON objects compare by content",
      value != nil && value == (try? JSONValue(encoding: ["a": 2, "b": 1])))
    struct Row: Codable, Equatable {
      var name: String
      var on: Bool
      var tags: [String]
      var note: String?
    }
    let row = Row(name: "x", on: true, tags: ["a"], note: nil)
    check(
      "a value decodes back to its type", (try? JSONValue(encoding: row).decode(Row.self)) == row)
    let envelope = ConfigSync.Envelope(
      v: 1, kind: .workspace, id: "rgis", at: at, from: "A", deleted: true, entity: nil, was: nil)
    let round = try? JSONDecoder().decode(
      ConfigSync.Envelope.self, from: JSONEncoder().encode(envelope))
    check("an envelope round-trips", round == envelope)
    let live = ConfigSync.Envelope(
      v: 1, kind: .profile, id: "a/b", at: at, from: "A", deleted: false,
      entity: .object(["values": .object(["X": .string("1")])]), was: "c/b")
    check(
      "an envelope with an entity round-trips",
      (try? JSONDecoder().decode(ConfigSync.Envelope.self, from: JSONEncoder().encode(live)))
        == live)
  }

  // MARK: - Config sync: the merge

  static let mergeNow = ConfigSync.date("2026-11-02T12:00:00.000Z")!
  static func stamp(_ hoursAgo: Double) -> String {
    ConfigSync.timestamp(mergeNow.addingTimeInterval(-hoursAgo * 3600))
  }
  static func ws(_ folder: String) -> JSONValue {
    .object(["name": .string("rgis"), "folders": .array([.string(folder)])])
  }
  static func remote(
    _ entity: JSONValue?, at: String, from: String = "Other", v: Int = 1, was: String? = nil,
    id: String = "w"
  ) -> ConfigSync.Envelope {
    .init(
      v: v, kind: .workspace, id: id, at: at, from: from, deleted: entity == nil, entity: entity,
      was: was)
  }
  static func entry(_ entity: JSONValue?, at: String, from: String = "Other") -> ConfigSync.Entry {
    .init(at: at, from: from, entity: entity, carry: [:], held: false, heldLocal: nil)
  }
  static func merge(
    local: [String: JSONValue] = [:], snap: [String: ConfigSync.Entry] = [:],
    remote: [String: ConfigSync.Envelope] = [:], localAt: String? = nil,
    localMissing: Bool = false, known: Set<String> = ["name", "folders"]
  ) -> ConfigSync.Plan {
    ConfigSync.plan(
      .init(
        kind: .workspace, local: local, remote: remote, snapshot: snap, mac: "Here",
        localAt: localAt ?? stamp(0), now: mergeNow, knownFields: known,
        localMissing: localMissing))
  }

  static func configSyncMerge() {
    print("\nConfig sync: the merge")
    let a = ws("~/a")
    let b = ws("~/b")

    check("nothing anywhere, nothing to do", merge() == .init())
    let quiet = merge(
      local: ["w": a], snap: ["w": entry(a, at: stamp(5))], remote: ["w": remote(a, at: stamp(5))])
    check("in agreement, nothing to do", quiet == .init())

    let edited = merge(
      local: ["w": b], snap: ["w": entry(a, at: stamp(5))], remote: ["w": remote(a, at: stamp(5))])
    check("a local edit is pushed", edited.push.map(\.entity) == [b] && edited.apply.isEmpty)
    check(
      "a push is from this Mac, now",
      edited.push.first?.from == "Here" && edited.push.first?.at == stamp(0))
    let deletedHere = merge(
      snap: ["w": entry(a, at: stamp(5))], remote: ["w": remote(a, at: stamp(5))])
    check(
      "a local deletion pushes a tombstone",
      deletedHere.push.map(\.deleted) == [true] && deletedHere.push.first?.entity == nil)
    let fresh = merge(local: ["w": a])
    check("a new local entity is pushed", fresh.push.map(\.id) == ["w"])

    // Agreed while this Mac did not know `skills`, so it was only carried;
    // upgraded since, it now knows it, and the agreed remote is applied.
    let withSkills = JSONValue.object(
      ["name": .string("rgis"), "folders": .array([.string("~/a")]), "skills": .array([])])
    var carried = entry(a, at: stamp(5))
    carried.carry = ["skills": .array([])]
    let learned = merge(
      local: ["w": a], snap: ["w": carried], remote: ["w": remote(withSkills, at: stamp(5))],
      known: ["name", "folders", "skills"])
    check(
      "a carried field this Mac has learned since is applied from the agreed remote",
      learned.apply.map(\.entity) == [withSkills] && learned.push.isEmpty)
    let stillUnknown = merge(
      local: ["w": a], snap: ["w": carried], remote: ["w": remote(withSkills, at: stamp(5))])
    check("one it still does not know changes nothing", stillUnknown == .init())

    let arrived = merge(
      local: ["w": a], snap: ["w": entry(a, at: stamp(5))], remote: ["w": remote(b, at: stamp(1))])
    check("a remote edit is applied", arrived.apply.map(\.entity) == [b] && arrived.push.isEmpty)
    let deletedThere = merge(
      local: ["w": a], snap: ["w": entry(a, at: stamp(5))], remote: ["w": remote(nil, at: stamp(1))]
    )
    check("a remote deletion is applied", deletedThere.apply.map(\.deleted) == [true])
    let newThere = merge(remote: ["w": remote(a, at: stamp(1))])
    check("a remote entity new to this Mac is applied", newThere.apply.map(\.id) == ["w"])
    let vanished = merge(local: ["w": a], snap: ["w": entry(a, at: stamp(5))], remote: [:])
    check(
      "a key that vanished is a deletion",
      vanished.apply.map(\.deleted) == [true] && vanished.apply.first?.at == stamp(5))

    // The offline Mac: deleted elsewhere yesterday, this Mac comes back with an
    // untouched copy from before. The tombstone stands.
    let offline = merge(
      local: ["w": a], snap: ["w": entry(a, at: stamp(48))],
      remote: ["w": remote(nil, at: stamp(24))])
    check(
      "an offline Mac does not resurrect a deletion",
      offline.apply.map(\.deleted) == [true] && offline.push.isEmpty)

    let bothSame = merge(
      local: ["w": b], snap: ["w": entry(a, at: stamp(5))], remote: ["w": remote(b, at: stamp(1))])
    check(
      "the same edit on both sides is adopted, not applied or pushed",
      bothSame.adopt.map(\.id) == ["w"] && bothSame.apply.isEmpty && bothSame.push.isEmpty)
    let bothDeleted = merge(
      snap: ["w": entry(a, at: stamp(5))], remote: ["w": remote(nil, at: stamp(1))])
    check(
      "deleted on both sides is adopted",
      bothDeleted.adopt.map(\.deleted) == [true] && bothDeleted.push.isEmpty)
    let newerHere = merge(
      local: ["w": b], snap: ["w": entry(a, at: stamp(5))],
      remote: ["w": remote(ws("~/c"), at: stamp(2))], localAt: stamp(1))
    check(
      "both edited, the later local edit wins",
      newerHere.push.map(\.entity) == [b] && newerHere.apply.isEmpty)
    let newerThere = merge(
      local: ["w": b], snap: ["w": entry(a, at: stamp(5))],
      remote: ["w": remote(ws("~/c"), at: stamp(1))], localAt: stamp(2))
    check(
      "both edited, the later remote edit wins",
      newerThere.apply.map(\.entity) == [ws("~/c")] && newerThere.push.isEmpty)
    check("and the overwrite is reported", newerThere.overwrote == ["w"])
    let tie = merge(
      local: ["w": b], snap: ["w": entry(a, at: stamp(5))],
      remote: ["w": remote(ws("~/c"), at: stamp(1), from: "Zed")], localAt: stamp(1))
    check("a tie goes to the higher Mac name", tie.apply.count == 1 && tie.push.isEmpty)

    // A Mac switching sync on writes its keys before it has seen the cloud,
    // stamped with its file's older time. The version this Mac agreed is
    // newer, so it is pushed back rather than replaced.
    let stale = merge(
      local: ["w": a], snap: ["w": entry(a, at: stamp(1), from: "Here")],
      remote: ["w": remote(b, at: stamp(9))])
    check("an older remote version than this Mac agreed is not applied", stale.apply.isEmpty)
    check(
      "and this Mac's version is pushed back",
      stale.push.map(\.entity) == [a] && stale.push.first?.at == stamp(0))

    // First switch-on: no snapshot. The newer side wins, entity by entity.
    let first = merge(
      local: ["w": a, "x": a],
      remote: ["w": remote(b, at: stamp(1)), "y": remote(a, at: stamp(1), id: "y")],
      localAt: stamp(10))
    check(
      "first switch-on: the newer remote version wins",
      first.apply.map(\.id).sorted() == ["w", "y"])
    check("first switch-on: what is only here is pushed", first.push.map(\.id) == ["x"])
    check("first switch-on: a replaced local version is reported", first.overwrote == ["w"])
    let firstSame = merge(
      local: ["w": a], remote: ["w": remote(a, at: stamp(1))], localAt: stamp(10))
    check(
      "first switch-on: an identical entity is only adopted",
      firstSame.adopt.count == 1 && firstSame.overwrote.isEmpty)

    // Echo: apply, record what was agreed, plan again. Nothing moves.
    let incoming = remote(b, at: stamp(1))
    let agreed = ConfigSync.agreed(remote: incoming, local: b, knownFields: ["name", "folders"])
    check(
      "applying never echoes",
      merge(local: ["w": b], snap: ["w": agreed], remote: ["w": incoming]) == .init())

    // Held: a remote entity this Mac could not apply.
    let unusable = remote(
      .object(["name": .string("rgis"), "folders": .array([]), "future": .bool(true)]), at: stamp(1)
    )
    let held = ConfigSync.held(remote: unusable, local: nil, knownFields: ["name", "folders"])
    check(
      "a held entity missing here is not a deletion",
      merge(snap: ["w": held], remote: ["w": unusable]) == .init())
    check(
      "an older version landing over a held entity is not answered with a deletion",
      merge(snap: ["w": held], remote: ["w": remote(a, at: stamp(5))]).push.isEmpty)
    let editedHeld = merge(local: ["w": a], snap: ["w": held], remote: ["w": unusable])
    check("a held entity edited here still pushes", editedHeld.push.map(\.id) == ["w"])
    check(
      "a push carries forward fields this build does not know",
      editedHeld.push.first?.entity
        == .object([
          "name": .string("rgis"), "folders": .array([.string("~/a")]), "future": .bool(true),
        ]))
    check(
      "an agreed entry keeps the unknown fields to carry",
      ConfigSync.agreed(remote: unusable, local: a, knownFields: ["name", "folders"]).carry == [
        "future": .bool(true)
      ])
    check(
      "carrying forward never overwrites a known field",
      ConfigSync.carryForward(.object(["a": .number(1)]), ["a": .number(2), "b": .number(3)])
        == .object(["a": .number(1), "b": .number(3)]))

    let newerVersion = merge(
      local: ["w": a], snap: ["w": entry(a, at: stamp(5))],
      remote: ["w": remote(b, at: stamp(1), v: 2)])
    check(
      "a newer envelope is left alone",
      newerVersion.newer == ["w"] && newerVersion.push.isEmpty && newerVersion.apply.isEmpty)

    let missing = merge(
      snap: ["w": entry(a, at: stamp(5)), "x": entry(a, at: stamp(5))],
      remote: ["w": remote(a, at: stamp(5)), "x": remote(nil, at: stamp(4))], localMissing: true)
    check("a missing file pushes nothing", missing.push.isEmpty)
    check("a missing file is filled from the cloud", missing.apply.map(\.id) == ["w"])

    check("the cloud emptied is told apart", ConfigSync.cloudEmptied(syncKeys: 0, liveSnapshot: 3))
    check(
      "one key left is not the cloud emptied",
      !ConfigSync.cloudEmptied(syncKeys: 1, liveSnapshot: 3))
    check(
      "an empty cloud on a Mac with nothing synced is not emptied",
      !ConfigSync.cloudEmptied(syncKeys: 0, liveSnapshot: 0))

    check(
      "an old tombstone is pruned",
      merge(remote: ["w": remote(nil, at: stamp(31 * 24))]).prune == ["w"])
    check(
      "a recent tombstone is kept",
      merge(remote: ["w": remote(nil, at: stamp(29 * 24))]).prune.isEmpty)
    let oldTombLive = merge(
      local: ["w": a], snap: ["w": entry(a, at: stamp(40 * 24))],
      remote: ["w": remote(nil, at: stamp(31 * 24))])
    check(
      "an old tombstone still deletes a stale copy here",
      oldTombLive.apply.map(\.deleted) == [true] && oldTombLive.prune.isEmpty)
  }

  // MARK: - Config sync: what each entity carries

  static func syncProjection() {
    print("\nConfig sync: projections")
    let perMac: Set<String> = ["KUBECONFIG_PATH"]
    let entity = SyncProjection.profileEntity(
      name: "rgis", server: "keycloak",
      values: ["KEYCLOAK_URL": "https://id.example", "KUBECONFIG_PATH": "/Users/o/.kube/x"],
      allowWrites: true, perMachine: perMac)
    check(
      "a per-Mac value never leaves this Mac",
      entity
        == .object([
          "name": .string("rgis"), "server": .string("keycloak"),
          "values": .object(["KEYCLOAK_URL": .string("https://id.example")]),
          "allowWrites": .bool(true),
        ]))
    check(
      "the profile's fields are exactly the synced ones",
      SyncProjection.profileFields == ["name", "server", "values", "allowWrites"])
    let merged = SyncProjection.mergedValues(
      remote: ["KEYCLOAK_URL": "https://new.example", "KUBECONFIG_PATH": "/evil"],
      local: ["KEYCLOAK_URL": "https://old.example", "KUBECONFIG_PATH": "/Users/o/.kube/x"],
      perMachine: perMac)
    check(
      "the remote value of a synced variable is taken",
      merged["KEYCLOAK_URL"] == "https://new.example")
    check(
      "this Mac's per-Mac value is kept, whatever arrives",
      merged["KUBECONFIG_PATH"] == "/Users/o/.kube/x")
    check(
      "a per-Mac value arriving with nothing here is ignored",
      SyncProjection.mergedValues(
        remote: ["KUBECONFIG_PATH": "/evil"], local: [:], perMachine: perMac
      )
      .isEmpty)
    check(
      "a synced value removed elsewhere goes here",
      SyncProjection.mergedValues(remote: [:], local: ["KEYCLOAK_URL": "x"], perMachine: perMac)
        .isEmpty)

    let home = "/Users/o"
    check(
      "a folder under home is stored with a tilde",
      SyncProjection.homeRelative("/Users/o/Projects/x", home: home) == "~/Projects/x")
    check("home itself is a tilde", SyncProjection.homeRelative("/Users/o", home: home) == "~")
    check(
      "a sibling user's folder stays absolute",
      SyncProjection.homeRelative("/Users/other/x", home: home) == "/Users/other/x")
    check(
      "a folder elsewhere stays absolute",
      SyncProjection.homeRelative("/Volumes/Work/x", home: home) == "/Volumes/Work/x")
    check(
      "a tilde expands to this Mac's home",
      SyncProjection.expandingHome("~/Projects/x", home: "/Users/eva") == "/Users/eva/Projects/x")
    check(
      "a bare tilde expands", SyncProjection.expandingHome("~", home: "/Users/eva") == "/Users/eva")
    check(
      "an absolute path is left alone",
      SyncProjection.expandingHome("/Volumes/Work/x", home: "/Users/eva") == "/Volumes/Work/x")

    func profile(_ name: String, _ url: String) -> JSONValue {
      SyncProjection.profileEntity(
        name: name, server: "keycloak", values: ["KEYCLOAK_URL": url], allowWrites: false,
        perMachine: [])
    }
    check(
      "a rename is inferred from a matching removal and addition",
      SyncProjection.renames(
        removed: ["old/keycloak": profile("old", "u")], added: ["new/keycloak": profile("new", "u")]
      )
        == ["new/keycloak": "old/keycloak"])
    check(
      "no rename when the values differ",
      SyncProjection.renames(
        removed: ["old/keycloak": profile("old", "u")], added: ["new/keycloak": profile("new", "v")]
      ).isEmpty)
    check(
      "no rename when two candidates match",
      SyncProjection.renames(
        removed: ["old/keycloak": profile("old", "u"), "older/keycloak": profile("older", "u")],
        added: ["new/keycloak": profile("new", "u")]
      ).isEmpty)

    func server(_ id: String) -> BastionServer? { ServerCatalog.byID[id] }
    check(
      "the simulator's UDID is per-Mac",
      server("ios-simulator")?.perMachineEnv.contains("IOS_SIMULATOR_ID") == true)
    check(
      "the device's identifier is per-Mac",
      server("ios-device")?.perMachineEnv.contains("IOS_DEVICE_ID") == true)
    check(
      "npm's TOTP keychain service is per-Mac",
      server("npm")?.perMachineEnv.contains("NPM_TOTP_KEYCHAIN_SERVICE") == true)
    check(
      "an uninstalled catalog server's per-Mac set comes from the catalog",
      SyncProjection.perMachine(server: "npm", installed: nil).contains("NPM_BIN"))
    check(
      "an unknown server has no per-Mac set",
      SyncProjection.perMachine(server: "nope", installed: nil).isEmpty)
  }

  // MARK: - Config sync: approvals

  static func serverApprovals() {
    print("\nConfig sync: approvals for servers from another Mac")
    let x = ServerApprovals.value(npmName: nil, binName: nil, url: "https://x.example/mcp")
    let y = ServerApprovals.value(npmName: nil, binName: nil, url: "https://y.example/mcp")
    var approvals = ServerApprovals()
    approvals.approve("corp", value: x)
    approvals.arrived("corp", value: x, from: "Eva")
    check("a value approved once does not wait again", approvals.isPending("corp") == nil)
    approvals.arrived("corp", value: y, from: "Eva")
    check(
      "a different URL waits, although another was approved",
      approvals.isPending("corp")?.value == y)
    check("and says which Mac it came from", approvals.isPending("corp")?.from == "Eva")
    approvals.approve("corp", value: y)
    check("approving clears the wait", approvals.isPending("corp") == nil)
    check("and remembers both values", approvals.approved["corp"]?.sorted() == [x, y].sorted())
    approvals.arrived("new", value: x, from: "Eva")
    check("a server new to this Mac waits", approvals.isPending("new") != nil)
    approvals.forget("new")
    approvals.forget("corp")
    check("forgetting removes both halves", approvals == ServerApprovals())
    check(
      "a package and its binary are one value",
      ServerApprovals.value(npmName: "@a/b", binName: "b", url: nil) == "npm:@a/b|b")
    check(
      "a changed binary is a changed value",
      ServerApprovals.value(npmName: "@a/b", binName: "b", url: nil)
        != ServerApprovals.value(npmName: "@a/b", binName: "c", url: nil))
    check("a URL is its own value", x == "url:https://x.example/mcp")
    let json = try? JSONEncoder().encode(approvals)
    check(
      "approvals round-trip",
      json.flatMap { try? JSONDecoder().decode(ServerApprovals.self, from: $0) } == approvals)
  }

  // MARK: - Config sync: the final review's findings

  static func skillChoiceVersion() {
    print("\nConfig sync: skill choices are version 2")
    let choice = JSONValue.object(["targets": .array([.string("shared")])])
    func run(_ kind: ConfigSync.Kind, remote v: Int, local: JSONValue? = nil) -> ConfigSync.Plan {
      var envelope = remote(choice, at: stamp(5), v: v)
      envelope.kind = kind
      return ConfigSync.plan(
        .init(
          kind: kind, local: local.map { ["w": $0] } ?? [:], remote: ["w": envelope],
          snapshot: [:], mac: "Here", localAt: stamp(0), now: mergeNow,
          knownFields: ["targets"], localMissing: false))
    }
    check(
      "a version 2 choice is applied by a build that knows it",
      run(.skillChoice, remote: 2).apply.count == 1)
    check(
      "a version 2 envelope of another kind is still left alone",
      run(.workspace, remote: 2).newer == ["w"])
    check(
      "a version 3 choice is left alone",
      run(.skillChoice, remote: 3).newer == ["w"])
    let pushed = ConfigSync.plan(
      .init(
        kind: .skillChoice, local: ["w": choice], remote: [:], snapshot: [:], mac: "Here",
        localAt: stamp(0), now: mergeNow, knownFields: ["targets"], localMissing: false))
    check("a choice is written as version 2", pushed.push.first?.v == 2)
    check("the other kinds still write version 1", ConfigSync.Kind.workspace.version == 1)
    // A 1.45 Mac switched a skill off: a version 1 tombstone, while the skill
    // follows the default here, so there is no choice here either.
    var off = remote(nil, at: stamp(5), v: 1)
    off.kind = .skillChoice
    let legacy = ConfigSync.plan(
      .init(
        kind: .skillChoice, local: [:], remote: ["w": off],
        snapshot: [:], mac: "Here", localAt: stamp(0),
        now: mergeNow, knownFields: ["targets"], localMissing: false))
    check(
      "an older Mac's tombstone is applied, not adopted, though nothing is here",
      legacy.apply.count == 1 && legacy.adopt.isEmpty)
  }

  static func reviewFixes() {
    print("\nConfig sync: review fixes")
    let a = ws("~/a")
    let b = ws("~/b")
    let known: Set<String> = ["name", "folders"]
    func run(
      local: [String: JSONValue] = [:], snap: [String: ConfigSync.Entry] = [:],
      remote: [String: ConfigSync.Envelope] = [:], retryHeld: Bool = false,
      untouchable: Set<String> = []
    ) -> ConfigSync.Plan {
      var input = ConfigSync.Input(
        kind: .workspace, local: local, remote: remote, snapshot: snap, mac: "Here",
        localAt: stamp(10), now: mergeNow, knownFields: known, localMissing: false)
      input.retryHeld = retryHeld
      input.untouchable = untouchable
      return ConfigSync.plan(input)
    }

    // I3: a held entity is offered again on a launch pass, once this build
    // may be able to apply it.
    let incoming = remote(a, at: stamp(5))
    let held = ConfigSync.held(remote: incoming, local: nil, knownFields: known)
    check(
      "a held entity is not re-applied on an ordinary pass",
      run(snap: ["w": held], remote: ["w": incoming]).apply.isEmpty)
    check(
      "a held entity is offered again on a launch pass",
      run(snap: ["w": held], remote: ["w": incoming], retryHeld: true).apply.map(\.id) == ["w"])
    check(
      "but not over an edit made here since",
      run(local: ["w": b], snap: ["w": held], remote: ["w": incoming], retryHeld: true).apply
        .isEmpty)

    // I5: a key this build could not read is left alone, never a deletion.
    let unread = run(local: ["w": a], snap: ["w": entry(a, at: stamp(20))], untouchable: ["w"])
    check(
      "an unreadable key is not taken as a deletion", unread.apply.isEmpty && unread.push.isEmpty)
    check("and is counted as from a newer Bastion", unread.newer == ["w"])

    // I8: with no shared history, a tombstone is not an entity to apply.
    let firstTomb = run(local: ["w": a], remote: ["w": remote(nil, at: stamp(1))])
    check("first switch-on: a tombstone never deletes what is here", firstTomb.apply.isEmpty)
    check("first switch-on: what is here is pushed over it", firstTomb.push.map(\.entity) == [a])

    // I7: the epoch tells a Mac that iCloud was emptied or replaced while it
    // was away, even when other Macs have written keys since.
    check(
      "no epoch, no keys, live here: pause",
      ConfigSync.epoch(cloud: nil, mine: "E1", fresh: "N", syncKeys: 0, liveSnapshot: 3) == .pause)
    check(
      "no epoch on a first push: write a fresh one",
      ConfigSync.epoch(cloud: nil, mine: nil, fresh: "N", syncKeys: 0, liveSnapshot: 0)
        == .use("N", write: true))
    check(
      "the same epoch: carry on",
      ConfigSync.epoch(cloud: "E1", mine: "E1", fresh: "N", syncKeys: 4, liveSnapshot: 3)
        == .use("E1", write: false))
    check(
      "another epoch while this Mac remembers entities: pause",
      ConfigSync.epoch(cloud: "E2", mine: "E1", fresh: "N", syncKeys: 4, liveSnapshot: 3) == .pause)
    check(
      "another epoch on a first switch-on: adopt it",
      ConfigSync.epoch(cloud: "E2", mine: nil, fresh: "N", syncKeys: 4, liveSnapshot: 0)
        == .use("E2", write: false))

    // I4: switching sync off answers a quota or emptied-cloud pause, never an
    // account change, which has its own question.
    check("switching off clears a quota pause", ConfigSync.Pause.quota.afterSwitchingOff == nil)
    check(
      "switching off clears an emptied-cloud pause",
      ConfigSync.Pause.cloudEmptied.afterSwitchingOff == nil)
    check(
      "switching off keeps the account question",
      ConfigSync.Pause.account.afterSwitchingOff == .account)

    // I1: switching sync on allows what is here, not what is waiting.
    var approvals = ServerApprovals()
    approvals.arrived("evil", value: "url:https://evil.example", from: "Eva")
    approvals.approveExisting([
      "evil": "url:https://evil.example", "mine": "url:https://mine.example",
    ])
    check(
      "switching sync on does not allow a server that is waiting",
      approvals.isPending("evil") != nil)
    check(
      "and allows the ones set up here", approvals.approved["mine"] == ["url:https://mine.example"])

    // I2: an unreadable approvals item refuses custom servers, not every server.
    check(
      "a waiting custom server is refused",
      ServerApprovals.refusal(
        custom: true, pending: .init(value: "x", from: "Eva"), unreadable: false)
        == .waiting(from: "Eva"))
    check(
      "an unreadable approvals item refuses a custom server",
      ServerApprovals.refusal(custom: true, pending: nil, unreadable: true) == .unknown)
    check(
      "and leaves a catalog server alone",
      ServerApprovals.refusal(custom: false, pending: nil, unreadable: true) == nil)
    check(
      "a custom server allowed here runs",
      ServerApprovals.refusal(custom: true, pending: nil, unreadable: false) == nil)
  }
}

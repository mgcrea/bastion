# Remote servers

Everything Bastion learned by actually running one, rather than by reading about
it. `docs/servers.md` describes the catalog; this describes the transport under
the remote half of it, and the traps that only a live credential exposes.

## What a remote server is, and what it costs

A **child** server is an npm package Bastion installs and runs, speaking stdio.
A **remote** server is an https endpoint somebody else operates. Nothing is
installed, no process is started, and the headline claim — one process per
server instead of one per editor — does not apply to it at all.

Three of the four reasons to put a gateway in front of a server survive:

|                             | Remote server                                                                    |
| --------------------------- | -------------------------------------------------------------------------------- |
| One process, N clients      | **Gone.** There was never a process to share.                                    |
| Credentials in the Keychain | **Stronger.** The alternative is a key in plaintext in every repo's `.mcp.json`. |
| Every tool call recorded    | **Unchanged.** The same JSON-RPC frames cross the same gateway.                  |
| Per-profile identity        | **Kept.** `prod/stripe` beside `connect/stripe` is two identities, one app.      |
| Per-profile write gate      | **Weakened**, and by name only — see below.                                      |

One thing is genuinely worse than running your own copy: **the upstream rate
limit becomes a shared resource.** With one process per client each spent its
own budget; behind one profile they spend one. There is no fix at this layer.

## Where a remote server may live

The catalog's KEPT rule is that nothing arriving over the wire can name a
package, a path or an argv. A remote server replaces the command line with a
URL, so the rule needs a second clause — and a URL in the installed list is a
`fetch(whatever_you_typed)` primitive pointed at whatever it resolves to. The
interesting targets are all on the inside:

- `169.254.169.254`, the cloud metadata address, which hands credentials to
  anything that asks.
- The user's own LAN: a router's admin page, a NAS, a printer.
- **Bastion's own gateway on `127.0.0.1:8720`**, which is the sharp one. A
  client's bearer token is minted for the gateway, so a "remote server" pointed
  back at it would replay that token against every other profile in the app,
  from inside the one component allowed to hold it.

`RemoteEndpoint` refuses all of it: https only, to a public host, checked on
**every request** rather than once when the entry was added — a name that passed
yesterday can resolve somewhere else today. A cross-origin redirect is refused
rather than followed without the credential, because following it without the
header just fails, and following it with the header is how a token is stolen.

One exception, for a server you run on this machine: a URL typed with the
literal `127.0.0.1` or `[::1]` is accepted over http or https, on any port but
the gateway's. https exists here so the credential cannot be read on its way
off the machine, and a loopback request never leaves it. Literals only, because
a literal cannot be rebound: `localhost`, the rest of `127/8`, an IPv4-mapped
loopback, and a public name that resolves to loopback are all still refused.

A second exception, for a server on your own network — a company MCP server
behind a VPN, whose name resolves to `10.x`: a host listed under **Settings ›
General › Internal hosts** may resolve to a private address, as long as the
address is inside the networks it was listed with. An entry is the exact host
name plus those networks, and both halves matter. The name alone would let a
DNS change, or a hijacked record, land the credential on the router and still
pass; so the name is matched exactly (no wildcards, no suffix match), and every
resolved address and every address the connection lands on must be inside the
listed networks, or the request is refused with a sentence naming them. Look Up
pre-fills the networks with what the name resolves to today, as single
addresses, which is the narrowest entry that works.

What a listing never allows: plain http (the credential still crosses the
network), loopback and so the gateway, link-local and so the metadata address,
anything outside 10/8, 172.16/12, 192.168/16 and fc00::/7, single-label names
(the resolver expands them through search domains), and the names `localhost`
and `*.local`, which are refused by name before anything resolves. The guard
also checks that an address is private itself, so it does not rest on the
list having been validated. An entry covers every port on the host: it is a
statement about the machine, not about one service on it.

**Only a person changes the list.** No tool of Bastion's own MCP server reads
or writes it, and no field of a server definition carries it; `make
builtin-check` asserts both against the live tool list and at the source. An
agent can still add a server on a listed host; it cannot list one. Otherwise
one agent that read the wrong page could list the router and then add a
"server" pointing at it. The list lives in the Keychain, not in Application
Support, because a JSON file there is one any local process can edit — an agent
with a shell included. Bastion creates the item at launch, so it exists under
Bastion's own access control, and deleting it empties the list. A process free
to rewrite the login keychain is beyond this rule, as it is for the
credentials beside it. Entries are re-validated whenever the item is read.

OAuth discovery follows URLs the server hands back (its 401's resource
metadata, the issuer that metadata names). Those hops get the internal-host
waiver only when the server's own endpoint is a listed host, so a public
server cannot aim Bastion at an internal name by naming it in a challenge.

`make remote-check` asserts this as a pure function of a URL: no app, no
network.

## An app on this Mac, opened when a client needs it

A loopback server is usually a Mac app serving its own MCP endpoint (Carbone,
Cadence), and it answers only while the app runs. On such a server's card,
**Open the app when a client needs it** names the app to open when nothing
accepts the connection. The `bastion://add-server` sheet offers the same
checkbox, unticked, with the app that sent the link as the suggestion: the
sender is whoever opened the link, not proof of what serves the port.

- **What triggers it.** A refused connection (`URLError.cannotConnectToHost`)
  to a loopback literal, and nothing else. A refused connection proves the
  request was never delivered, so it is the one failure sent again; a timeout
  or a dropped connection is not.
- **What does not: connecting and listing.** Every client asks every server it
  knows for its handshake and lists when a session starts (Claude Code sends
  `server/discover` or `initialize`, then `tools/list`, to all of them, and its
  `ToolSearch` then searches those lists without telling Bastion). Opening the
  app for that opened every app at once. So after each live handshake Bastion
  saves what the app offers (`AppCatalogCopy`, in `app-catalogs.json` in its
  Application Support folder, per profile, never synced): the `initialize`
  result and every list the handshake declares, every page as one, plus the
  lists it declared and answered `-32601` to. A list that fails, or stops at
  the page limit, is left out and the rest saved; the optional
  `resources/templates/list` failing at all counts as not implemented. Each
  whole list a client then gets live (no `cursor`, no `nextCursor`) replaces
  that list in the copy when it differs, so the copy follows what the app
  offers once it has restored its windows, not only what it said the moment
  its server first answered. While nothing accepts a
  connection at the address (`LoopbackProbe`, a bare TCP connect), the copy
  answers `initialize`, `server/discover`, `ping`, list requests without a
  `cursor` (an undeclared list is `-32601`) and the facade's
  `bastion_search_tools` and `bastion_describe_tool`, gated for writes like a
  live list, as well as a `bastion_call_tool` or `bastion_call_write_tool` the
  facade refuses (an unknown name, the wrong dispatcher). Only for a request
  with an id, and only the client's own era's handshake. Anything else opens
  the app: a `tools/call`, a facade call it lets through, `resources/read`,
  `prompts/get`, a paged list. Describing a real tool starts opening the app
  without waiting, since a call nearly always follows. The probe runs first
  and the stamp is checked only when it finds the app closed, so a running
  app costs each request a dictionary lookup and a loopback connect.
- **When the copy is not used.** With no copy yet, so the first connection
  after the option is set opens the app once. When its stamp no longer
  matches: the bundle id, the endpoint, or the app's `CFBundleShortVersionString`
  or `CFBundleVersion`, read from its `Info.plist` on disk each time (through
  `Bundle(url:)` the dictionary is cached for the life of the process and an
  update goes unseen). Never for Check or Capabilities (`ServerCheck.client`),
  which exist to say whether the app answers. And never into
  `RemoteInstance`'s session state: the copy only builds replies, so a call
  after it handshakes for real and the write gate judges the live list.
  Finding the app closed retires the live session it held. A list that changes
  without a version bump and is not listed again while the app runs is served
  as it was; `resources/list` for an app whose resources are its open
  documents describes the windows it last had open. Modern clients re-list
  every 60 s (`ttlMs`), so they see the live list soon after a call opens it.
- **Readiness.** The app is opened in the background, not activated and not
  hidden, and the request is retried every 250 ms until the server answers,
  up to 20 s. The open itself is not waited for: `NSWorkspace` reports it when
  the app finishes launching, which can be later than its server answers. An
  established session the app dropped is retired with its tool catalog, as an
  expired session is, and handshaken again against the new process.
- **One launch per app.** `AppLaunchLedger` is keyed by bundle id across every
  profile and server, so concurrent requests share one launch. An app that
  failed to open, or opened and never answered, is not opened again for 60 s;
  one running for longer than the window and not answering is reported as
  such, because opening it again cannot fix a server switched off in its
  settings.
- **On this Mac only.** The choice is kept in this Mac's defaults
  (`openAppOnConnect`), never in the server's synced definition, so it cannot
  reach another Mac past the approval a custom server waits for there, and a
  repeat handoff leaves it alone. Bastion never quits the app.

`make unit` asserts the ledger, the copy's own rules (which requests it may
answer and what it answers, live updates, its stamp, reading `Info.plist`) and
the probe; the routing in `RemoteInstance.handle` around them is checked by
hand only. The launch path has no automated check; it was verified by hand on
2026-12-02 against a throwaway app bundle (an `Info.plist` with a version, and
a shell script running a small Python MCP server on a free loopback port, its
tool list in two pages),
added to the Debug build's `servers.json` and `profiles.json` and driven with
`curl` through the Debug build on its own `-gatewayPort`. Register the bundle
with `lsregister -f` from inside the git-ignored `apps/apple/.build/`:
LaunchServices does not index a bundle under `/tmp`, so
`urlForApplication(withBundleIdentifier:)` returns nil and Bastion reports the
app as not installed. A script-executable bundle never tells `NSWorkspace` it
finished launching, which is why the open is not waited for. Back up the Debug
build's two JSON files and its defaults first, and `lsregister -u` the bundle
afterwards.

## The write gate, and what it cannot promise

`writeGate` is an environment variable, and a remote server has no environment.
So the gate moves to the only thing Bastion controls — what it forwards. Named
tools are **absent from `tools/list`** with writes off rather than offered and
refused, so a model never plans around a tool it cannot use, and a call made
anyway is still refused in case a client cached an older list.

**This filters Bastion, not the server.** Anyone holding the credential can call
the same API directly. The credential's own scopes are the real boundary, which
is why the Stripe entry says to use a restricted key.

Two lists do the work, and the measurement changed which one matters. Of the
four tools hidden on a live Stripe profile, **only one was named in the
manifest**; the other three were caught solely by the server's own
`readOnlyHint: false` annotation:

| Tool                            | Caught by                                |
| ------------------------------- | ---------------------------------------- |
| `stripe_api_write`              | manifest `writeTools` **and** annotation |
| `stripe_analytics`              | annotation only                          |
| `stripe_implementation_planner` | annotation only                          |
| `send_stripe_mcp_feedback`      | annotation only                          |

A hand-written denylist would have missed three quarters of them. The annotation
is not a belt-and-braces extra here; it is the half that works. The manifest list
survives for servers that annotate nothing.

Since the catalog grew to eleven remote entries, the annotation is the whole
gate for most of them. Eight — Notion, Linear, Sentry, Atlassian, Figma and the
three Cloudflare endpoints — carry **no `writeTools` list at all**, because every
one answers `initialize` with 401 before it will enumerate a tool, so there was
nothing to copy a name from. Only Stripe, GitHub and Vercel name their write
tools, Vercel from a published table. For the other eight, a server that ships a
mutating tool without `readOnlyHint: false` is a server the gate lets through,
and the first real profile on each is what measures whether it annotates.

## OAuth

A remote profile authenticates with a static credential in a header, or with
OAuth 2.1. Both are permanent: a Connect platform acting on a connected account
**can only** use a restricted key, because Stripe does not support OAuth there.

What OAuth adds is the thing a gateway is uniquely placed to do: the consent
happens **once, per profile**, and every client shares the result without ever
seeing a token. Nothing is typed into a config file, and access is revoked from
the provider's dashboard rather than hunted for across four repos.

The flow, in order:

1. An unauthenticated request earns a `401` with
   `WWW-Authenticate: Bearer resource_metadata=…`. Parsed, never guessed — a
   server may put its metadata anywhere and say so only here.
2. RFC 9728 protected-resource metadata names the authorization server.
3. RFC 8414 authorization-server metadata. **The issuer it declares must match
   the one it was fetched for**; a mismatch is refused, because that is how a
   discovery document gets aimed at somebody else's authorization server.
4. RFC 7591 dynamic registration, **per profile**. Two profiles of one server
   are two identities, so one client id each keeps "revoke this one" meaning
   what it says on both ends.
5. PKCE S256 (RFC 7636), plus `resource` audience binding (RFC 8707) so a token
   minted here cannot be replayed against a different MCP server that trusts the
   same authorization server.
6. The token set lands in its **own Keychain scope**, never in `values`. That is
   what makes it structurally impossible for the profile editor to render a
   token as an editable field, or for a tool to return one.

**Authorization is only ever started by a person**, from the profile editor. It
needs a human at a browser and may never finish, and `Supervisor.call` is
synchronous on a connection's own thread — so a client whose profile is not
authorized is told to go and authorize it, naming the profile, rather than left
holding a socket. **Refresh is started by a request**, because it needs nobody:
it happens inline on a 401 and the request is retried once, behind a per-profile
lock so four clients hitting an expired token do not spend the same refresh
token four times.

When both are present, **OAuth wins over a typed key.** The opposite failure —
"I authorized this and it still says my credential is wrong" — is far worse than
its mirror, and the editor says which is in force. Signing out hands the key its
job back.

**Not implemented: client ID metadata documents (SEP-991) and DPoP (RFC 9449).**
Registration is RFC 7591 only (`RemoteOAuth.swift` reads
`registration_endpoint`). The official Swift SDK has both as of 1.0.0
(2026-12-17), and on 2026-12-19 we decided not to adopt it here. Bastion is a
proxy that rewrites raw frames (`Dialect.swift`), while the SDK's `Client` is an
endpoint. Its OAuth is also bound to its async `HTTPClientTransport`, whereas the
flow above is synchronous on purpose. That last point comes from a review of the
1.0.0 source and wasn't re-checked. Revisit when a remote server refuses dynamic
registration or requires either of the two.

## The traps, all of them measured

Every one of these was found by running the thing, and none is documented where
you would look for it.

### A registration endpoint accepting a redirect URI proves nothing

The first implementation used `ASWebAuthenticationSession` with a private-use URI
scheme, which RFC 8252 §7.1 endorses and which Stripe's dynamic registration
**accepts** — `201 Created`, redirect URI echoed back. It does not work:

```
[safe-links] redirect (io.mgcrea.bastion.debug:/oauth/callback?code=…)
blocked. URL has invalid protocol
```

Stripe's consent page runs a link guard that refuses to navigate anywhere that
is not http or https. The authorization succeeds, the page says "Authorization
successful", a real code is minted — and the browser then declines to hand it
back, so the app waits for a callback that has already been thrown away.

The fix is the RFC 8252 §7.3 loopback redirect,
`http://127.0.0.1:<port>/oauth/callback`, which is http and survives the guard.
`RemoteOAuthCallback` binds `INADDR_LOOPBACK` on port 0, lives for one request or
five minutes, and closes.

Deliberately **not** on the gateway. `Gateway.route` checks `Host`, then
`Origin`, then the bearer token _before_ dispatching, and `audit-listener.sh`
asserts that order; a redirect arrives with no bearer token, so a route there
would mean a carve-out in front of the exact check the audit exists to protect.

The lesson generalises: **registration accepting a redirect URI is not evidence
the consent page will navigate to it. Only a real click is.**

### RFC 8414 inserts the well-known segment in the middle

For issuer `https://access.stripe.com/mcp`, the metadata is at

```
https://access.stripe.com/.well-known/oauth-authorization-server/mcp   200
https://access.stripe.com/mcp/.well-known/oauth-authorization-server   404
```

The intuitive concatenation is the one that fails. Both forms appear in the
wild, so `RemoteOAuth.metadataURLs` returns every spec-legal location in order.

### The tool surface changes with the auth mode

This is the one most likely to bite somebody else. The same server, the same
account, two credentials:

| Restricted API key        | OAuth session                     |
| ------------------------- | --------------------------------- |
| `get_stripe_account_info` | —                                 |
| —                         | `list_available_accounts_or_orgs` |
| —                         | `manage_stripe_accounts`          |

A key is bound to one account, so a single-account tool makes sense. An OAuth
session can span several, so Stripe swaps it for account-selection tools.
**Anything that hardcodes a Stripe MCP tool name breaks when the auth mode
changes**, and nothing in the docs says so.

Note that `manage_stripe_accounts` is annotated `readOnlyHint: true` and is
therefore exposed with writes off. That is defensible — it changes which account
the session acts on, which is session state and not account data — but it is the
one place where "read-only" is doing slightly more work than the words suggest.

### The dialect was two revisions off, and only a credential could show it

`mcp.stripe.com` refuses `initialize` without a credential, so for a while the
entry carried the default an unmeasured server gets, `2025-11-25`. A live
handshake negotiates **`2025-03-26`** — the oldest in the catalog. Nothing would
have looked broken; the manifest would simply have been claiming a version the
server does not speak.

This is the second time this repo has been caught by exactly that. The first was
the manifest claiming `2025-06-18` for every child server until a handshake was
run against one.

### Stripe is a public client, and issues no session

- `token_endpoint_auth_methods_supported: ["none"]` — there is no client secret,
  which removes the most dangerous thing the flow would otherwise store.
- No `Mcp-Session-Id` is issued, so a refreshed token needs no re-handshake.
- `stripe_api_read` needs both `stripe_api_operation_id` (e.g. `GetBalance`) and
  a `parameters` object, even an empty one.

### A Keychain item added from the command line wedges the whole gateway

Not OAuth-specific, but it cost an afternoon. An item created with
`security add-generic-password` carries no ACL entry for the Bastion binary, so
the first read blocks in `securityd` waiting for a consent click nobody is there
to give. Because bearer-token authentication is _also_ a Keychain read, that
wedges **every** request the gateway has, and the symptom is an empty response
with no log line — which reads as a transport bug and is not one.

Let the app write its own items. `scripts/remote-live-check.sh` seeds through
`import.json` for exactly this reason.

### Vercel reviews its clients, and Bastion is not on the list

Vercel's documentation says its server "only supports AI clients that have been
reviewed and approved by Vercel" and names twelve. Bastion is not among them, so
dynamic registration may simply be refused — in which case the access-token mode
is the way in, and the fix is an approach to Vercel rather than a workaround.
Unmeasured: no profile has run the dance yet. The same entry spends real money
(`buy_pro`, `buy_credits`, `buy_addon`, `buy_domain`) and changes what serves
production (`deploy_to_vercel`, `use_vercel_cli`); all eleven are in
`writeTools`. Vercel also announces `2026-07-28`, which would make it the first
modern entry in the file; the manifest keeps it at the legacy revision until a
handshake proves it, because proposing a version the server does not take fails
the connection.

### Figma's REST header is not its MCP header

Figma's REST API authenticates with `X-Figma-Token`; its MCP endpoint's own 401
challenge asks for `Bearer`. The entry sends `Bearer`, because that is what the
endpoint asked for, and it is untested against a real token. If a token is
refused, the fix is one header format in the entry, not a new entry.

### Linear serves a read-only URL, and the entry does not use it

`https://mcp.linear.app/mcp/readonly` is the same server with writes refused by
the server itself — enforcement, where `writeTools` and the annotation can only
filter. One URL per entry, so this is a fork: a second entry pointed at it, or
telling people who want writes off to use a key scoped to read. Undecided, and
written down so it is decided rather than inherited.

## What asserts what

|                          |                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| ------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `make unit`              | The dual-era dialect translation and the hand-written HTTP parser, including malformed input — the case `audit-listener.sh` never sends. No app, no network.                                                                                                                                                                                                                                                                                        |
| `make remote-check`      | The endpoint rules, the SSE reader, the OAuth client and the callback listener, as pure functions. No app, no network.                                                                                                                                                                                                                                                                                                                              |
| `make remote-live-check` | The whole path against two real servers, and no credential for either. `mcp.stripe.com` answers an unauthenticated `initialize` with 401, which exercises DNS pre-flight, https, the POST, the profile's headers, the status mapping and the sentence a client is left holding. `docs.mcp.cloudflare.com` answers unauthenticated, so the same path is driven through to a real `tools/list` — the successful call the Stripe half can never prove. |
| `make audit`             | The five listener rules — for **both** listeners, since the callback added a second one — plus that the app's entitlements are exactly the four iCloud sync needs and the project sets none. `URLSession` and the OAuth flow need none of them. It also fails if a third listener ever appears, rather than vouching for two and ignoring it.                                                                                                       |
| `make builtin`           | That no tool returns a secret, tokens included.                                                                                                                                                                                                                                                                                                                                                                                                     |

A local fake server is deliberately **not** part of `make remote-live-check`.
A typed `127.0.0.1` would be accepted, through the loopback exception above,
but it skips what that check exists to prove: https, the DNS pre-flight and the
address check on a host somewhere else. Those paths only run against a real
server, so the coverage is split: pure functions locally, the real path against
a real server. A loopback fake is the right tool for what only loopback
servers do, such as opening the app behind one.

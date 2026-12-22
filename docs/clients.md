# Clients

`docs/servers.md` describes what Bastion runs and `docs/remote-servers.md` the
transport under the remote half of it. This describes the other end: the eight
MCP clients Bastion knows how to configure, why they do not all get the same
entry, and what the client pane can and cannot tell you about a file it does not
own.

Eight **clients**, which is not quite eight rows. Claude Code reads
`CLAUDE_CONFIG_DIR`, so one Mac can run several of its profiles side by side and
each gets a row of its own — see [Claude Code's config
directories](#claude-codes-config-directories).

## The nine clients

| Client          | Config                                                            | Root key      | Format | Transport  |
| --------------- | ----------------------------------------------------------------- | ------------- | ------ | ---------- |
| Claude Code     | `~/.claude.json`                                                  | `mcpServers`  | JSON   | HTTP       |
| Claude Desktop  | `~/Library/Application Support/Claude/claude_desktop_config.json` | `mcpServers`  | JSON   | bridge     |
| VS Code         | `~/Library/Application Support/Code/User/mcp.json`                | `servers`     | JSON   | HTTP       |
| Cursor          | `~/.cursor/mcp.json`                                              | `mcpServers`  | JSON   | HTTP       |
| LM Studio       | `~/.lmstudio/mcp.json`                                            | `mcpServers`  | JSON   | **bridge** |
| Windsurf        | `~/.codeium/windsurf/mcp_config.json`                             | `mcpServers`  | JSON   | **bridge** |
| ChatGPT & Codex | `~/.codex/config.toml`                                            | `mcp_servers` | TOML   | HTTP       |
| Antigravity CLI | `~/.gemini/config/mcp_config.json`                                | `mcpServers`  | JSON   | HTTP       |
| Grok Build      | `~/.grok/config.toml`                                             | `mcp_servers` | TOML   | HTTP       |

Three disagreements shape the whole design, and none is Bastion's to fix.
Clients disagree about **where servers live** in the file — `mcpServers` here,
`servers` there, `mcp_servers` in a third — about **what the file is written
in**, and about **whether they can reach a URL at all**.

The last row is one client rather than three: the ChatGPT desktop app, the Codex
CLI and the Codex IDE extension all read that same file. Three rows would mean
three gateway tokens overwriting each other in it, and an unwire of any one of
them taking the other two out.

**A token says which client is asking. It does not say what that client may
reach.** Revoking one client's token signs out that client and no other, and the
audit line records which one made every call — that is what per-client buys. It
is not a permission boundary: any valid token reaches every profile, every
server and Bastion's own control plane, so a token lifted out of one client's
config is as good as any other. The boundary is the file it sits in, which is
why every config Bastion writes is chmod'ed 0600, backups included.

VS Code's path is `User/mcp.json`, deliberately not `User/settings.json`.
settings.json is JSONC: it has comments and trailing commas, and round-tripping
it through `JSONSerialization` would silently delete every comment in a file the
user hand-wrote. mcp.json is strict JSON and is where VS Code keeps MCP servers
anyway. Codex has no equivalent escape — its servers live in the same file as
everything else it is configured with — which is what [the one TOML
clients](#the-toml-clients) is about.

The last two arrived from Cupertino, which had them first and which this list is
otherwise kept in step with. Both get the bridge, and neither for Claude
Desktop's reason — they get it because nobody has _checked_ that they take a
URL in the shape this app writes.

LM Studio demonstrably reaches remote servers: the config it was added from
holds three. But all three are a bare `url` with no `type` beside it and no
header anywhere in the file, and the entry Bastion writes for `.http` is `type`,
`url` and `headers` — so the token-carrying half is the unverified half.
Windsurf was not installed at all, and its documented remote shape is a
`serverUrl` key this app does not write.

The asymmetry is the point: a bridge entry spawns a process, which is a cost. An
HTTP entry a client silently ignores is a client that does not work, with nothing
on either side saying why. Either row moves to `.http` the moment somebody
watches a header carry a token into it.

Antigravity CLI (`agy`) is the case where somebody did, before the row
existed. Its own `agy mcp add` writes a remote server the Windsurf way, a
`serverUrl` and `headers` with no `type`, but it reads `type`/`url`/`headers`
too: against agy 1.5.18, a probe server on loopback saw
`Authorization: Bearer …` on `server/discover`, `initialize` and `tools/list`
from an entry of either shape. So it gets `.http`. Its own edits keep the entry
as written: `agy mcp disable` adds `disabled: true` beside Bastion's keys, which
a rewire then leaves alone. Two things it does that the other rows do not:

- **It rewrites the file `0644`.** Any `agy mcp add`, `enable` or `disable`
  replaces the `0600` file Bastion wrote with a world-readable one, token
  included, and nothing puts it back until Bastion next writes it.
- **The row is the CLI only.** The Antigravity IDE is a separate application,
  and nothing has yet shown it reading `~/.gemini/config/mcp_config.json`, so
  the row has no bundle id and draws the terminal glyph.

Skills are a separate question. agy reads a repository's `.agents/skills`,
which Bastion already links, and a global `~/.gemini/config/skills`, which it
does not.

Grok Build (`grok`) takes Codex's `[mcp_servers.<name>]` tables, with one
difference that matters: request headers go under `headers`. grok 1.0.92 reports
Codex's `http_headers` as an unrecognized field and drops it, so an entry
written the Codex way reaches Bastion with no token. Grok also reads the global
`mcpServers` of `~/.claude.json`, which is how it reached Bastion before it had
a row; an entry in its own file outranks that one, so wiring it stops Grok
depending on one Claude account's config. It does not read that file's
per-folder blocks, so workspace profiles reach it only through
[its own project file](#codex-grok-build-and-antigravity-a-file-in-the-folder).

## Claude Code's config directories

Every other client here is one application reading one file, and the table above
can name it. Claude Code is not. It reads `CLAUDE_CONFIG_DIR`, so one Mac can run
several independent profiles, each with its own server list, and Bastion cannot
know their names in advance.

**The default profile's config file sits outside its config directory.** With the
variable unset, the directory is `~/.claude` and the file is `~/.claude.json`.
Set it to `~/.claude-skitrust` and the file moves inside, to
`~/.claude-skitrust/.claude.json`. That asymmetry is the one trap in this
feature, and it has teeth: a recent Claude Code also writes a
`~/.claude/.claude.json` holding a few hundred bytes of first-run bookkeeping and
no `mcpServers` at all. A rule shaped "is there a `.claude.json` in this
directory" therefore finds a file for the default profile and finds the **wrong
one**. So the default row is a literal, exactly as it has always been, and
discovery only ever answers about the others.

Bastion looks for `~/.claude-<name>` directories — with the dash, which is what
excludes `.claude.json`, `.claude.json.backup`, `.claude.json.bastion-backup`
and every other sibling a tool has ever left beside the real file. A detected
directory earns a row only if it already holds a `.claude.json`; a directory
named by hand in Settings earns one either way, because somebody asked for it.
`~/.claude` offered explicitly is dropped rather than duplicated: two rows over
one file would mean two gateway tokens overwriting each other in it, which is the
same trap [the ChatGPT & Codex row](#the-eight-clients) exists to avoid.

Each row is a full client. Its id is `claude-code@<name>`, it gets **its own
gateway token**, its own entry in the audit log, and its own Configure button.
Revoking one profile's token signs out that profile and no other — which a
hand-copied config cannot do, because it carries the first profile's token.

The id's `@` is the one place a client id has ever had structure, and everything
that reads an id reduces it to the **family** before deciding anything about the
client itself. `claude-code@skitrust` is a Claude Code, so it defers tool schemas
and is never fronted with the facade. What stays keyed on the full id is what is
genuinely per-file: the token, and the per-client tool-loading override.

### Bastion will not adopt a config directory it has not written

`rewire` keeps every wired client's config current when profiles change, and it
decides what is wired by asking whether the file holds an entry that looks like
one of Bastion's — a loopback URL with three path segments. It never looks at the
token.

A second Claude profile populated by **copying entries out of the first** passes
that test without Bastion ever having touched the file. Left alone, the first
launch after this shipped would rewrite somebody's hand-made config unasked,
which is precisely what `isWired` says must not happen: _a client Bastion has
never been configured into stays untouched._

So a discovered profile row is left out of automatic rewiring until Configure has
been pressed on it once. The pane says so on any such row that already holds
Bastion-shaped entries. Pressing Configure renames those entries to the current
`<profile>-<server>` scheme in place — `merged` drops an entry of ours that
reaches an endpoint being written under a different key, so the file gains no
duplicates — issues the profile its own token, and leaves a `.bastion-backup`
beside it. The default `claude-code` row has no suffix and is not gated, so
nothing about an existing install changes.

Detection is a switch in Settings, along with a list of directories to name by
hand for a config directory that lives somewhere no scan would look.

## Only Bastion

A Claude Code profile picks up MCP servers from four places: its
`.claude.json`, a repository's `.mcp.json`, every plugin it has installed
(the ones synced down from the claude.ai account included), and claude.ai's
connectors. Bastion writes the first. The last two arrive unasked: the
knowledge-work plugins alone declare about forty hosted servers.

**Only Bastion** is a switch on each Claude Code row, and `set_client_lockdown`
over MCP. It writes two keys into that profile's `settings.json`:

- `disableClaudeAiConnectors: true`
- `allowedMcpServers`: `http://127.0.0.1:<port>/s/*`, then one exact rule
  for every server already in the profile's `.claude.json` that Bastion did
  not write, a `serverUrl` for one with a URL and a `serverCommand` (command
  and args) for one that spawns. Global servers come first, then each project
  folder's by path, keys sorted.

The list is additive. Bastion adds the rules that are missing and rewrites its
own wildcard when the port moves, but never removes an entry it did not write:
a `{"serverName": "repo-db"}` you added by hand stays through every refresh.

So the servers somebody configured on purpose keep working, and everything a
plugin or claude.ai adds is filtered out. A repository's `.mcp.json` is
filtered too. It is hygiene, not a boundary: a project's own settings can
widen the list, and only `allowManagedMcpServersOnly` in managed settings
would stop that. The switch writes Claude Code's `settings.json` only, so
Claude Desktop's chat and Cowork keep their own connectors, which are managed in
claude.ai's settings.

**The file is spliced, not serialised.** `settings.json` is hand-edited, so
`ClientSettingsSplice` finds the two members and replaces only their bytes,
the way swift-mcp-kit's `WiringTOML` treats Codex. A file it cannot round-trip (a
comment, a trailing comma, a key set twice) reads as `unreadable`, and nothing
is written. Foundation accepts a trailing comma; the splice's own lexer does
not, and its word is the one that counts. A non-empty object comes back byte
for byte; an empty one round-trips as `{}`, and a file Bastion created returns
to `{}\n`. The write is the same one every client gets: backup, temp and swap,
`0600`, refused if the file moved since it was read.

**What is Bastion's.** `clientLockdown` in Bastion's defaults records, per
client, which of the two keys Bastion added. Turning the switch off removes
those and nothing else, so a `disableClaudeAiConnectors: true` somebody set
by hand outlives it. An `allowedMcpServers` already in Bastion's shape is
recorded too, even when it needed no rewrite, and turning off removes the whole
list, hand-added entries included, because the key is Bastion's. If a recorded key has been edited out of Bastion's shape
since, turning the switch off refuses (`drifted`) rather than discard the edit:
the card asks before replacing, and over MCP the caller passes `force: true`.
`deniedMcpServers` is never read or written. Unwiring a client turns its switch
off first, since an allowlist naming a Bastion that is no longer wired would
block every server the profile has. Unwiring does not stop at a hand edit: it
drops the edited keys from the record, removes the keys still in Bastion's
shape, and logs the ones it left.

| State         | Meaning                                                                                                                                               |
| ------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| `on`          | Both keys are what Bastion would write now.                                                                                                           |
| `stale`       | Ours, but a planned rule is missing: a server was added, or the port moved. Entries Bastion doesn't recognise don't count.                            |
| `drifted`     | A key Bastion wrote was edited out of its shape (`disableClaudeAiConnectors` anything but `true`, the wildcard gone); _Update_ asks before replacing. |
| `left behind` | Switched off, and Bastion's wildcard is still in the file.                                                                                            |
| `unreadable`  | The splice refused the file.                                                                                                                          |

`rewire` refreshes every switched-on profile, so a stale list gains its missing
rules on the next launch or profile change, and nothing in it is removed except
an old Bastion wildcard; a Debug build never does this unasked.

Between those, `LockdownWatcher` watches each switched-on profile's
`.claude.json`. When another app adds a server to it (Cupertino switching on a
surface, `claude mcp add`), the list is `stale` about a second later and is
brought current the same way. Claude Code hides a server its allowlist refuses,
with nothing in `/mcp` saying why, so waiting for the next launch meant a server
that was configured and silently absent. Only `stale` is acted on: Claude Code
rewrites that file on every session, and a `drifted` or `unreadable` list
would otherwise log a refusal every time. The watcher is vnode sources on the
file and its folder rather than FSEvents, because the default profile's file
sits in the home folder; `make config-watch-check` drives it against real files.

### Release check

With the switch on for a profile:

    CLAUDE_CONFIG_DIR=<dir> claude mcp list

shows no line starting `plugin:` or `claude.ai`, and every Bastion entry plus
every server the card lists as allowed. Verified on 2026-10-12 against Claude
Code 2.1.296: the wildcard matched all 24 Bastion entries, exact rules matched
an HTTP server and a stdio bridge, and every plugin server, URL-less
placeholders included, was filtered.

## What a client pays to be wired at all

Every client wired to a profile is sent every tool definition that profile's
server exposes, before it can call one, and holds them for the whole
conversation. That is the largest fixed charge a shared gateway imposes:
`prod/appstore-connect` is 85 tools and about 26.2k tokens per connect. The
profile row in the window carries the figure, so it is readable rather than
inferred.

Some clients already handle this themselves. Claude Code, Claude Desktop, Codex,
the Antigravity CLI and Grok Build all defer a tool's schema until something
reaches for it, so their windows hold the names at most. The editors and LM
Studio are not known to, and take the whole listing on connect.

Not known to is doing real work in that sentence. Bastion cannot see deferral
from where it stands — it happens between the client and the model, above MCP,
and the gateway is served the same `tools/list` either way. Every entry is
therefore a reading somebody took, and this page said the opposite about Claude
Desktop until one was taken on 2026-09-08: wired a one-tool server carrying a
freshly generated token in its schema, asked Desktop to quote it, watched it
answer NOT AVAILABLE and then call the tool with that exact value. Codex 0.179.0,
the Antigravity CLI 1.6.1 and Grok Build 2.0.25 did the same on 2026-12-21. The
ChatGPT app shares Codex's entry and was not probed on its own. A client nobody
has probed is listed as not deferring, which is the safe direction and not a
claim about what it does.

**Bastion never fronts a client that defers by itself**, whatever a profile says.
That is not only because it would buy back the names and little else. It would
take something away: the client's own search would then be indexing Bastion's
three generic entries instead of the server's eighty-five, so
`bastion_search_tools` stays findable by "app store connect" while
`app_store_connect_list_builds` stops being findable by "testflight build".

**Load tools on demand** (Settings › General, on by default) is Bastion's answer
for the clients that cannot. With it on, a client is served three tools instead
of the server's own:

| Tool                      | What it does                                                     |
| ------------------------- | ---------------------------------------------------------------- |
| `bastion_search_tools`    | Names and one-line summaries for a query; empty lists everything |
| `bastion_describe_tool`   | One tool's full input schema, by exact name                      |
| `bastion_call_tool`       | Runs one, by name and arguments — never a known write            |
| `bastion_call_write_tool` | Runs a mutating one; present only where Bastion can classify     |

`prod/appstore-connect` becomes three tools and about 0.4k tokens on connect,
with the full index costing about 3.2k only if something asks for it. Nothing
becomes unreachable, and a client still holding a pre-toggle list keeps working:
a real tool name is forwarded as it always was.

The search is deliberately forgiving, because the index is the only way in and a
query that comes back empty sends the model to the full listing this exists to
avoid. It matches whole descriptions rather than the one-line summary it prints,
it folds a plural onto the singular a description happens to use, and when no
tool carries every word it returns the ones that carried the most and says so —
naming the word that missed, so the next query can drop it.

MCP has no method for fetching a schema later — `inputSchema` is required in a
`tools/list` entry — so an index and a dispatcher is the only shape lazy
discovery can take. Doing it in the gateway rather than buying a facade server
is what keeps it honest: Bastion opens `bastion_call_tool` back up into the
`tools/call` it stands for before the audit chain, the Activity window or the
write gate sees the frame, so all three go on naming the real tool.

**What it costs is on the client's side.** Every call arrives at the editor as
one of the two dispatchers, so a per-tool approval rule there — Claude Code's
`mcp__appstore-connect__app_store_connect_update_app`, say — collapses into one
rule covering every tool of that KIND on that server.

The split is what keeps that survivable. Where Bastion can tell reads from
writes, `bastion_call_tool` refuses anything mutating and points at
`bastion_call_write_tool`, so allowlisting the first one cannot run a write. It
is enforced rather than annotated: `bastion_call_tool` still carries no
`readOnlyHint`, because a tool in neither the manifest's `writeTools` nor the
server's own annotations is unclassified, and claiming read-only for it would
move a guess into the editor's confirmation prompt. A server Bastion cannot
classify keeps the three tools and the old, coarser bargain. Bastion's own gate is unaffected: a
write tool is still absent from the index and still refused by the dispatcher
for a profile with writes off. But the editor's gate is coarser, which is why it
was off by default until 1.32.

It is on by default now, and app-wide with nothing narrower, because the other
two questions below turned out to carry the whole decision. It had a per-profile
override until 1.11 and a per-server one until 1.32, and both asked a person
whether a listing is big enough to be worth searching — which the floor answers
from the listing itself, on every `tools/list`, and keeps answering as the
server grows. A choice stored under either is ignored. Somebody who turned the
switch off keeps it off; only a machine that never touched it moved.

So the switch is one of three questions. _Does anybody want this at all_ is the
switch; _does this client need the help_ is per client; and _would fronting this
listing actually buy anything_ is measured. The facade applies where all three
say yes. The gateway knows which client is asking because the bearer token
identifies it, so the first two resolve together on every request — and a
per-profile or per-server answer could never have expressed the client one
anyway, since a profile feeds every client wired to it at once.

**The third is a floor, and it is the reason a small server is left alone even
with the switch on.** A listing is fronted only when it has at least twice as
many tools as the facade would send in its place, and costs at least twice as
many tokens. Both terms have to hold, and the first is the one that decides the
real cases: what this feature sells is not compression but SELECTION —
eighty-five schemas go unsent because an agent needed two of them. A server
exposing three tools offers no selection to make, so the index costs two round
trips to learn what one listing already said, and the search has three entries to
search.

That matters most for the remote servers in the catalog, several of which are
already this design. Cloudflare's hosted endpoint exposes `search`, `execute` and
`docs`; Stripe ships a read and a write dispatcher beside its own search. Those
listings are not small in bytes — Cloudflare's three descriptions measure about
1.7k tokens — so a floor counting bytes alone would happily front them and buy
nothing. Bastion cannot recover what a vendor's own dispatcher already took away
either: the real tool name upstream _is_ `execute`, so the audit row says
`execute` whether Bastion fronts it or not, and the one advantage of doing this
in the gateway does not apply.

The floor is measured rather than listed on purpose. A set of vendors known to
front their own tools would rot the first time one of them unpacked its
dispatcher, and it would do nothing for the small child server that has the same
problem and no vendor to name. Where it holds, the server's card says so instead
of showing a saving of nothing, and `get_server` reports it as
`lazy_tools_note`. It governs what is ADVERTISED only: a client still holding a
fronted list can go on calling through it.

The client half lives in that client's own pane, under Context, as the same
tri-state. Its default is Bastion's list of clients known to defer, which is a
claim about evidence rather than a capability lookup: a client nobody has watched
defer is treated as one that does not, so a switch somebody turned on cannot
quietly do nothing.

Override it to **No** if a client on that list is not actually deferring on this
machine. For Claude Code, `ENABLE_TOOL_SEARCH=false`, a custom
`ANTHROPIC_BASE_URL`, or a build before 2.1.191 all turn it off, and none of the
three is visible from Bastion's side. Codex before 0.142.2, or one running a
model its catalog does not know, may not defer either. Override it to **Yes** for a client that
has started deferring since the reading was taken — the picker is shown for every
client, not only the ones on the list, for exactly that case.

## Why Claude Desktop gets a bridge

Four clients get a URL and no child process of their own:

```json
{
  "type": "http",
  "url": "http://127.0.0.1:8720/s/prod/stripe",
  "headers": { "Authorization": "Bearer …" }
}
```

Codex takes a URL too, in its own spelling — no `type`, because a `url` is what
makes an entry streamable HTTP there, and `http_headers` because that is the
field that takes a literal token (`bearer_token_env_var` names an environment
variable, and Bastion has no way to put one in Codex's environment):

```toml
[mcp_servers.stripe]
url = "http://127.0.0.1:8720/s/prod/stripe"
http_headers = { Authorization = "Bearer …" }
```

Claude Desktop gets `bastion-bridge` instead, spawned per server:

```json
{
  "command": "…/Bastion.app/Contents/Helpers/bastion-bridge",
  "args": ["--profile=prod", "--server=stripe"],
  "env": { "BASTION_TOKEN": "…" }
}
```

**Both doors to a URL are closed, and only one of them is visible from the file.**

1. `claude_desktop_config.json` is validated against a **stdio-only schema**.
   Entries need a `command`; `type: "http"` and `url` fail validation. This is
   the door the config file shows you, and it is the reason the ecosystem
   converged on `npx mcp-remote <url>` as a stdio shim — the same shape as
   `bastion-bridge`, arrived at for the same reason.

2. Claude Desktop **does** reach remote MCP servers, through Custom Connectors
   (Settings → Connectors), which take a URL. But Claude connects to a custom
   connector **from Anthropic's cloud infrastructure rather than from the local
   device**, across every client — the server has to be reachable from
   Anthropic's public IP ranges. `http://127.0.0.1:8720` is unreachable by
   construction.

The bridge is not a lesser door for it. A host that sends a `progressToken` gets
`notifications/progress` as they happen either way: Bastion answers the POST
with an SSE stream, and the bridge writes each frame to stdout as its own line,
which is exactly the shape a stdio host already reads. Nothing about a call that
did not ask for progress changes shape.

So the bridge is not the current best option for Claude Desktop pending better
support upstream. It is the **only** option, and door 2 is the one that keeps it
that way regardless of what Claude Desktop adds next: Bastion's gateway is
loopback-only, and that is the security posture rather than an implementation
detail. Anyone proposing to retire the bridge has to answer door 2 first.

Verified against Anthropic's help centre on 2026-08-31:
[getting started with custom connectors](https://support.anthropic.com/en/articles/11175166-getting-started-with-custom-connectors-using-remote-mcp),
[building custom connectors](https://support.anthropic.com/en/articles/11503834-building-custom-connectors-via-remote-mcp-servers).

**A third door exists, but not for a subscriber's Desktop.** Claude Desktop in
_third-party mode_ (inference through an organisation's LLM gateway, set up by
an applied configuration document or MDM) takes remote servers from that
document's `managedMcpServers` key, entries shaped
`{name, transport: "http", url, oauth: true}`, and "connects to each entry
directly" with its own OAuth sign-in. Without the inference settings Desktop
ignores the key, and an MDM profile overrides a local document. Source:
ToolHive's `thv client connector` (stacklok/toolhive#6840, merged 2026-10-16),
read 2026-10-21, not tried here. Unverified: whether that mode accepts a
loopback URL, and whether a static `Authorization` header can stand in for OAuth
(the PR mentions a `headers` field it chose not to write). It changes nothing for
the ordinary Claude subscriber, who has no applied document.

The bridge itself is thin, and `apps/apple/BastionBridge/main.swift` opens with
why. It holds no credential beyond the token it is handed, opens no protected
path, and makes exactly one kind of network call: a POST to `127.0.0.1`. The
supervised child, the Keychain and the audit record are all on the far side of
it. It is **not** a byte pump — HTTP is request/response, so each JSON-RPC frame
has to be recognised, sent as its own POST and matched back to a reply, which is
why it reads frames rather than chunks.

### One failure mode the pane cannot see

Newer Claude Desktop builds are reported to respond to a config that fails
validation by **silently dropping the entire `mcpServers` map on load** — so one
hand-added HTTP entry takes every valid stdio entry with it, Bastion's included.
This is from community writeups rather than official documentation, so treat it
as likely rather than certain.

Bastion only ever writes valid stdio entries into that file and so cannot cause
it. What matters is that Bastion also cannot **detect** it: the file on disk
still audits as `configured` while Claude Desktop is running none of it. If
Claude Desktop shows no Bastion tools against a green pane, this is the first
thing to check, and `claude_desktop_config.json.bastion-backup` is the recovery
path.

## The TOML clients

Most of the configs are JSON and are serialised from a dictionary, which is
safe because the files hold nothing but data. `~/.codex/config.toml` is not like
that, and Grok Build's `~/.grok/config.toml` goes through the same splice for
the same reason. On the machine this was written against it carries twenty-seven
`[projects."…"]` tables, a `[features]` block, a `[shell_environment_policy.set]`
table and a multi-line string full of markdown — hand-written structure and
prose, with the MCP servers a small part of it.

So there is no TOML library here, and that is the same objection that keeps VS
Code on `mcp.json`: **round-tripping somebody's hand-written file through any
serialiser reformats it and deletes its comments.** swift-mcp-kit's `WiringTOML`
(Bastion's own `ClientWiringTOML` before it moved to the kit, fixes included) instead
locates the lines that hold MCP servers, replaces those, and quotes every other
byte of the file verbatim. A wire against the real config produces a `diff` with
one hunk in it, and that hunk is a pure addition.

### The invariant

> The scanner may fail to **describe** a server. It must never fail to **name**
> one.

A server it could see but not parse still appears in the servers dictionary,
which makes `isOurs` false, which makes `collisions` refuse to write over it. If
it were dropped instead, `collisions` would see nothing in the way, a wire would
append a second `[mcp_servers.<name>]`, and **a duplicate key does not cost one
entry — it makes the whole file fail to parse**, taking every server and every
project trust level with it. That is a read bug with a catastrophic write
consequence, and it is why extents and values are two different jobs:

- The **lexer** decides where a table starts and stops. It may refuse, and a
  refusal makes the client read as `unreadable` — which makes every write path
  refuse too, because they all begin with a read.
- The **value parser** is best effort and never refuses. A value it cannot type
  is omitted rather than guessed; `identity` returning nothing is already a case
  the pane knows how to render.

It refuses a dotted key under `[mcp_servers]`, an array of tables, a multi-line
inline table, an unterminated string and non-UTF-8 bytes, naming the line —
because the remedy for each is a person looking at it.

### What a span is

A server's lines run from its `[mcp_servers.<name>]` header to the last line
under it that says something, **not** to the next header. The blank line and the
comment above the next table belong to the next table, which is what stops an
unwire eating somebody's section separator. Leading comments are never part of a
span either: an unwire may leave an orphan comment, which is strictly better
than deleting a user's prose. A server can own more than one span —
`[mcp_servers.node_repl.env]` is a second one — and removing the server takes
both.

New blocks land just past the last `mcp_servers` span in the file, counting the
ones about to be deleted. Counting those too is what puts a second wire in the
same place as the first, and it groups Bastion's entries with the servers
already there rather than stranding them past an unrelated table.

A deleted block takes the blank line above it, and a written block always puts
one back — even when one is already there. Insertion and deletion are then exact
inverses, which is what makes **wire → unwire return the original bytes**. The
conditional version was prettier by one blank line and ate a blank line the user
had written.

One case cannot round-trip exactly, and it is worth stating rather than glossing:
a file with **no final newline** has to gain one before anything can be appended,
and an unwire has no way to know that newline was Bastion's.

### Two traps worth naming

Swift's `"\r\n"` is **one** `Character` — a grapheme cluster — so `c == "\n"` is
false for a CRLF break and `hasSuffix("\n")` is false for a CRLF-terminated
string. An early version read a whole CRLF file as a single line, found no
servers in it, and appended blocks to the end of what it thought was line one.
There is one named definition of what ends a line now.

And the file's multi-line string of markdown sits directly above the first
server. Prose is allowed to contain a `[` at column 0, a `#`, and the words of a
table header. A line scanner that does not track `"""` and `'''` mints servers
out of somebody's commit-message notes and then deletes the lines it invented.

### What the ChatGPT app does to this file

The ChatGPT desktop app **rewrites `config.toml` on launch**, and is reported to
set `enabled = false` on a server it did not expect
([openai/codex#34807](https://github.com/openai/codex/issues/34807)). Three
consequences, none of them fatal:

- **Formatting.** Bastion's guarantee is one-directional: _Bastion_ does not
  reformat this file. If the ChatGPT app serialises and rewrites it, comments and
  ordering are lost and that is not Bastion's doing — but
  `config.toml.bastion-backup` is then a snapshot of the last pre-rewrite
  formatting and will be stale. Codex CLI users who never launch the desktop app
  get the full guarantee.
- **Spans moving.** Harmless. Every read rescans and nothing is cached.
- **`enabled = false` landing on one of ours.** This is the real one. The entry
  still points where it should, so `isOurs` still claims it and the audit still
  says `configured` while Codex runs none of it — the Claude Desktop blind spot
  above, **except detectable**, because the fact is a key in the file rather than
  something done quietly at load. The row says so, and says the remedy:
  _Configure_ re-renders the whole block from the entry Bastion builds, and
  `enabled` is not in it.

### Per-project `.codex/config.toml`

Codex also reads a `.codex/config.toml` inside a repository, and Bastion writes
one there for workspace profiles, with no token in it. See
[Workspaces](#codex-grok-build-and-antigravity-a-file-in-the-folder). Codex's
`[projects."…"]` tables in the global file carry `trust_level`, **not
servers**, so the client pane still renders no "Project servers" card for Codex:
reading them as an MCP project scope would be a lie.

## What goes in the file, and what never does

The entry carries a **bearer token issued to that client**. It never carries a
credential. That split is what makes writing somebody else's config defensible
at all: what leaks if the file leaks is a revocable loopback token, not a
brokerage refresh token.

One token per client, minted once and **reused** rather than reminted. Minting
replaces the Keychain item, and every config already carrying the old token would
stop working — so re-running _Configure_ to pick up a newly added server would
silently break the entries it was not touching.

The key an entry is filed under is `<prefix><profile>-<server>`, where the prefix
is the `clientKeyPrefix` setting and is **empty by default**. It used to be a
hard-coded `bastion-`, which is Bastion's opinion imposed on a file somebody else
owns, and it is not free: the key becomes part of every tool name the model
reads, so a `shopify` entry is `mcp__bastion_shopify__…` for as long as the
config lives.

The profile name is in every key, including for a server that has only one. That
is a change: the key used to be a bare `<prefix><server>` until a second profile
of the same server appeared, at which point both grew the profile name. It read
better, and it made the shape of one profile's key depend on how many _siblings_
it had — so adding a second profile silently renamed the first one's entry, and
nothing rewrote the configs already holding the old name. The new profile stayed
invisible to every client until somebody pressed _Configure_ again, and because
the entry already in the file still resolved, it looked like the new profile had
been ignored rather than like anything was broken.

Configs written under the old scheme are renamed in place, once, on first launch
of the build that changed it. The rename is safe because `merged` drops an entry
of ours that reaches an endpoint being written under a different key, so the old
`shopify` and the new `prod-shopify` never coexist.

## Workspaces

A workspace is a named set of folders plus the profiles that should appear only
there. A profile in any workspace leaves every client's global list, except
the clients a workspace [also makes it global in](#also-global-in-some-clients),
and is written into Claude Code's per-folder project blocks
(`projects[<folder>].mcpServers` in `.claude.json`) for the folders its
workspaces resolve to.

Claude Code files a project block under the **git repository root** and applies
it in every subfolder and worktree. Outside git it applies to that exact folder
only (measured 2026-09-22). So a folder is resolved before it is written: one
inside a repository becomes that repository, and any other folder becomes itself
plus every repository up to three levels below it, plus every plain folder on the
way down to one of them. Without those, a session started in
`~/Projects/rgis/rgis-ai`, between the picked folder and its repositories, got
nothing. A plain folder with no repository below it is left out. Hidden folders
and `node_modules` are skipped.

Resolution runs again on every rewire, and an FSEvents stream over every
workspace's folders asks for one when a repository appears or disappears below
them: a clone, `git init` in a plain folder, a deletion. Changes inside a
repository, which are nearly everything a working tree reports, are ignored
(`WorkspaceScope.isRelevantChange`), and a rescan that finds the same keys
writes nothing.

Workspaces are managed in the main window. With none, the sidebar's server list
is one Servers section as it always was. With some, each workspace is a section
and Everywhere, the profiles in no workspace, comes last. Dragging a server row
moves the profiles it holds; a server whose profiles sit in different sections
gets a row in each, captioned with the profile names. A workspace's page holds
its folders, what they reach, its profiles and its skills.

Keys are physical paths, from `realpath(3)`. `URL.resolvingSymlinksInPath()`
strips a leading `/private`, and Claude Code keys by the path `getcwd` returns,
which keeps it — a block filed under `/tmp/x` is one it never reads for a
session in `/private/tmp/x`, and `wiring-check` holds that line.

Nothing records where Bastion wrote. `isOurs` claims the entries, as it does in
the global block, so a folder or profile taken out of a workspace is cleaned up
on the next write, and Unwire strips every project block too.

Every entry lives in `~/.claude.json`. Nothing is written inside the folders,
except a workspace's skills, which are linked into each folder's
`.agents/skills`. A parent folder fans out: on 2026-10-31 three workspaces over
`~/Projects/{apps,mgcrea,houses,rgis}` held 207 project blocks with a Bastion
entry, about 38 KB of a 274 KB file. Each entry is a type, a loopback URL and
the client's bearer token, the same token in every block. 162 of the 207 were
for folders Claude Code had never opened, which it ignores until a session
starts there.

Two shapes the scan misses, both seen in `~/Projects/rgis`: a repository more
than three levels below the picked folder, and a repository nested inside
another, since the scan never descends into a repository. Which key Claude Code
uses for a nested repository was not measured; the innermost root is the
assumption.

### Also global in some clients

Some clients have no folders to scope to. Claude Desktop's chat and Cowork
read only the global list, so before this setting a workspace profile could
reach them only by moving to Everywhere, which puts it in every client. Now
each profile on a workspace's page has a globe menu listing the clients on this
Mac. A client ticked there gets the profile in its global list too, exactly as
if the profile were in no workspace, and every other client keeps the folder
scoping. `upsert_workspace` takes the same thing as `global_in`.

It is stored on the workspace, as `globalIn`: profile id → client ids, left out
of `workspaces.json` while empty. Three choices behind that:

- **Per workspace, not per profile.** A profile dragged to another workspace
  or to Everywhere loses its list, and a profile in two workspaces is global in
  a client when either workspace says so.
- **Full client ids.** `claude-code@skitrust` and `claude-code` are separate
  entries, because each config directory is its own client.
  An id no client on this Mac has is kept and shown so it can be cleared, since
  the list syncs to Macs whose clients differ.
- **Global wins over the folder.** A client that gets a profile globally does
  not also get it in its project blocks or project files. Otherwise Claude Code
  would list it twice, once from each scope.

Unticking a client takes the entry back out of that client's global block on
the same rewire, by the same `retiring` path a newly scoped profile takes.

### Codex, Grok Build and Antigravity: a file in the folder

Only Claude Code keeps project scope in its own config. Three other clients read
a file inside the folder, each walking up from the working directory, and
Bastion writes that file for every folder a workspace resolves to. Measured on
2026-11-28 against Codex 0.172, Grok Build 1.0.92 and agy 1.5.19, from a
session started two folders below the repository root:

| Client          | File Bastion writes                                     | Reaches Bastion through             | Read when                                                                                  |
| --------------- | ------------------------------------------------------- | ----------------------------------- | ------------------------------------------------------------------------------------------ |
| ChatGPT & Codex | `.codex/config.toml`                                    | bastion-bridge with `--token-file=` | the folder is trusted (`[projects."…"] trust_level = "trusted"` in `~/.codex/config.toml`) |
| Grok Build      | `.grok/config.toml`                                     | HTTP, with `bearer_token_file`      | the folder is trusted (`~/.grok/trusted_folders.toml`)                                     |
| Antigravity CLI | `.agents/plugins/bastion/{plugin.json,mcp_config.json}` | bastion-bridge with `--token-file=` | always: a workspace plugin needs no enable step and no trust                               |

To measure again after a client update, put a throwaway git repository's files
in front of a loopback server that logs each request's `Authorization` header,
and start a real session in a subfolder. The listing commands are not enough,
and each CLI has a trap:

- **Grok:** `grok mcp doctor <name>` starts the server and logs a handshake. It
  suggests "re-run with --trust", but no such flag exists. Trust the folder by
  adding `[folders."<path>"] trusted = true` to `~/.grok/trusted_folders.toml`,
  and put the file back afterwards. Grok's own manual is in
  `~/.grok/docs/user-guide/` (MCP: `07-mcp-servers.md`).
- **Codex:** a `-c 'projects."<path>".trust_level="trusted"'` override does not
  count as trust, so `codex mcp list` hides the project server. Add a real
  `[projects."<path>"]` table to `~/.codex/config.toml`, then remove it.
  `codex exec` waits on stdin unless given `</dev/null`.
- **agy:** `agy plugin list` and `agy mcp list` do not show workspace plugins.
  Run a turn, `agy -p "…" </dev/null`, and watch the server get launched. agy
  ships no manual on disk; `strings ~/.local/bin/agy | grep mcp_config` is
  where its plugin and MCP docs are.

**No token goes into the folder.** That was the objection that kept these
clients out of workspaces: a file in a repository is one `git add -A` from a
public commit. The entries name a file instead,
`~/Library/Application Support/io.mgcrea.bastion/client-tokens/<client>` (0600,
in a 0700 folder), holding the same token the client's own config already
carries. Grok reads it on every request through `bearer_token_file`. Codex and
agy have no such key for an HTTP server, only an environment variable that
nothing would set for them, so their entries spawn bastion-bridge, which reads
the file at launch. A config somebody edits to carry `BASTION_TOKEN` in `env`
still works: the environment wins.

**The files stay out of git** through a second block in the repository's
`.git/info/exclude`, `# >>> bastion mcp`, beside the skills block and with
markers of its own. It lists only the files Bastion holds in that repository,
across every client, so Codex's unwire does not take Grok's line out.

**A file Bastion did not write is never edited.** Ownership is the ledger
below, not the shape of the entries: these entries carry no token, so a
teammate can commit one, and a change to a tracked file shows in `git status`
whatever the exclude says. A folder whose `.codex/config.toml`,
`.grok/config.toml` or `.agents/plugins/bastion` was there before Bastion wrote
it is left alone, logged and named in the client pane. Inside a file of
Bastion's, a key somebody else's entry already holds is skipped, and the user's
own keys on Bastion's entries (`enabled = false`, `disabled: true`, a timeout)
survive a rewrite, as they do in the global files.

**The home folder is never a project folder.** A workspace given `~`, or a
repository whose `.codex` links to `~/.codex`, would make the client's own
global config a project file and strip every global entry from it; agy reads
`~/.agents` as its global customization folder. Bastion refuses a folder that
is the home folder, or whose project file resolves to the client's global
config.

**Worktrees get their own copy.** Claude Code applies a repository's project
block in every worktree. An untracked file is not in a worktree's checkout, and
each of these clients stops walking up at the worktree's root, so every
worktree listed under `.git/worktrees/*/gitdir` is written too. A worktree made
after the last rewire waits for the next one.

**A ledger, unlike Claude Code's blocks.** Those all live in one file, where
`isOurs` finds every one of them. Project files can be in any folder, so
`project-files.json` in Application Support records the folders each client's
last write left holding an entry, and a folder taken out of a workspace is found
there and emptied. A file that ends up holding nothing else is deleted, and the
folders Bastion created for it are removed with `rmdir`, which refuses a folder
with anything left in it. A folder that is missing (an unmounted volume) or
whose file no longer parses stays in the ledger, and a ledger that will not
decode stops project files from being written at all rather than treating
every file Bastion wrote as somebody else's.

Grok's trust is granted, Codex's is only reported. A session reads
`.grok/config.toml` after the folder is named in `~/.grok/trusted_folders.toml`,
and trust of a parent does not cover a nested git checkout, so a rewire adds
`trusted = true` for each folder Bastion holds a Grok project file in. That
same decision also lets the folder's hooks, instructions and skills run.
`trusted = false` is left as written: the pane still says Grok is ignoring the
file. A grant is removed when the folder stops holding a project file, and
only while its table is still the `trusted` and `decided_at` lines Bastion
wrote. Codex's pane reads `trust_level` and says so beside a folder neither it
nor any folder above it is in; Bastion does not write that file. agy
namespaces a plugin's servers, so `prod-shopify` is `bastion_prod-shopify`
there.

Every other client keeps per-project servers in files Bastion has not
measured, and does not get scoped profiles.

This is about what a session **sees**, not what it may reach. Every token a
client holds sits in the same file, which the agent can read, and any token
reaches every profile (see above). A per-workspace token would protect nothing
until that changes.

## Keeping configs current

Adding or removing a profile rewrites the config of **every client already wired
to Bastion**, immediately. Before that, `wire` ran from the _Configure_ button
and from the `wire_client` tool and nowhere else, so a profile added anywhere
else left every client holding the previous answer with nothing on screen to say
so.

Two limits are deliberate:

- A client Bastion has never been configured into is **left alone**. Wiring is
  somebody's decision, and a profile save is not a way to make it for them. The
  test is whether the file already holds an entry `isOurs` claims — not whether
  it matches what the current build would write, which is exactly what a config
  written under an older key scheme does not do.
- A rewrite that fails — a read-only file, a locked one, an entry of somebody
  else's standing in the way — is **logged, not raised**. The profile is
  Bastion's own state and the config is a copy of it; failing the save because a
  copy could not be updated would be the tail wagging the dog. The Clients pane
  goes on reporting what each file actually holds.

A **Debug build never does any of this**, and neither does any check script that
spawns one. A Debug build keeps its own `profiles.json` under
`io.mgcrea.bastion.debug` but shares every client config with the installed
Release app, so an automatic write from one puts entries into the real
`~/.claude.json` from a profile set that is not the user's — `make builtin` did
exactly that once, leaving three `checkro-bastion` entries and a `prod-reddit`
matching no profile behind. `-autoWireClients YES` turns it back on for a
developer exercising the path. Pressing _Configure_ is unaffected in either
build: that one is somebody asking.

The same launch pass also brings configs written under the older key scheme up
to date, and it runs on **every** launch rather than once behind a flag. A
one-shot cannot finish the job — a client whose config was locked or colliding on
the first launch would keep its old names for good. Repeating costs nothing because a write that
would change no bytes is refused before it takes a backup, in both formats.

Removing a profile is the one case that needs telling rather than inferring:
every other entry a rewrite removes is recognised by colliding with one it is
writing, and a profile that no longer exists produces nothing to collide with. So
the removal passes its own `profile/server` pair through explicitly, and without
that its key would survive in every config as an entry pointing at an endpoint
the gateway has stopped serving.

## Recognising Bastion's own entries

`isOurs` is the load-bearing predicate: it decides what _Remove Bastion's
entries_ takes out, what a rename may clean up, and what the app refuses to
touch. It is deliberately **narrow**, and deliberately **not** compared against
the current bridge path or port:

- A `command` ending in `/Contents/Helpers/bastion-bridge` — wherever the bundle
  was at the time. An entry left by a copy that has since moved is exactly the
  one worth cleaning up, and refusing to recognise it would leave a dead entry in
  somebody's config forever.
- A URL matching the endpoint grammar exactly: a loopback host (`127.0.0.1`,
  `localhost`, `::1`) and exactly `/s/<profile>/<server>`. A loopback URL that is
  not two segments under `/s/` is somebody else's local server, and Bastion has
  no business rewriting it.

Everything else is somebody else's, permanently.

Note what is **not** in that list: `type`. Nothing in the policy layer reads it,
which is why a Codex entry — `url` and `http_headers`, no `type` — flows through
`isOurs`, `target`, the audit, the collision check and the merge without any of
them learning the file is TOML. The format shows up in exactly two places: the
function that opens the file, and the one that writes it.

## Which clients are shown

Knowing how to configure a client and having it installed are different facts,
and only the second is about this Mac. The sidebar lists the installed ones and
drops the whole _Clients_ section when there are none: a row that cannot be acted
on is a support burden with no action attached, and nobody needs to be told their
Mac is missing an editor they never wanted. `isInstalled` asks LaunchServices
first, so an editor in `~/Applications` or on a second volume counts, and falls
back to the config directory for the two clients that are a command rather than
an app.

`list_clients` filters the same way and then says what it left out:

```json
{
  "clients": [{ "id": "claude-code", "installed": true, "status": "configured" }],
  "not_installed": ["cursor", "windsurf"],
  "note": "Not on this Mac, so not listed: Cursor, Windsurf. Bastion can still wire any of them; pass include_not_installed for their rows."
}
```

Named rather than dropped, which is the one place this parts company with the
sidebar. A window can afford to say nothing about an absent client, because the
person reading it knows what they have installed. An agent does not, and one that
cannot see `cursor` anywhere will report Bastion as unable to configure Cursor
rather than reporting Cursor as absent. `include_not_installed` gives the full
rows back.

Neither filter narrows what can be wired. `wire_client` resolves against the
whole list, so wiring a client before installing it works and writes the config
it will read on first launch.

## What the client pane reports

The pane re-reads the config on **every redraw** and caches nothing. The file
belongs to another application that may have rewritten it a second ago, so a
remembered status is a claim about a file this app did not watch. It is one read
per pass, though, feeding every panel — the status, the per-entry badges and both
foreign lists used to be independent reads, each free to disagree with the
others.

### Per entry

| Badge               | Meaning                                                      | Remedy                           |
| ------------------- | ------------------------------------------------------------ | -------------------------------- |
| `configured`        | Ours, pointing where it should.                              | —                                |
| `not written`       | No entry under that key.                                     | _Configure_                      |
| `points elsewhere`  | Ours, but at a previous build, port, or the other transport. | _Configure_ rewrites it.         |
| `taken`             | Present, and **not** ours.                                   | Change the prefix, or remove it. |
| `server off`        | Ours, and its server is switched off in Bastion.             | _Configure_ takes it out.        |
| `needs credentials` | Ours, and its profile has nothing to authenticate with.      | Sign in, or _Configure_.         |

The distinction between the last two is the whole point. `points elsewhere` is a
drifted copy of ours and the remedy is to write over it; `taken` is somebody
else's server, and writing over it **is** the damage. An entry of the wrong
_shape_ is stale too — a config wired before the bridge existed holds an HTTP
entry, and that is precisely the one worth rewriting.

The header sentence is the same per-entry states reduced, in this precedence:
collides ▸ stale ▸ not configured (when _all_ are missing) ▸ incomplete ▸
configured. Header and badges are two renderings of one computation, which is how
they are kept from disagreeing about a file neither of them owns.

### Profiles that are left out

Bastion writes a profile to a client only while a request under it could be
answered. Two things hold one back:

- its server is switched off;
- it is missing a credential: a required variable is unset, or none of the
  server's sign-in methods is satisfied. This is `ProfileEnvironment.missing`,
  the same rule the gateway refuses a request by.

A server that signs itself in (`childOAuth`, such as Reddit) is never held back
for that, because it can work signed out and only the running server knows.

An entry for either used to stay in the file, on the argument that failing with
Bastion's own sentence beats vanishing. In practice every session of every client
connected to it at startup, failed, and handed the failure to the model.

`ProfileStore.forClients` and `withheldFromClients` are the one definition.
_Configure_, `wire_client`, `list_clients`, the pane, the sidebar dot and the
per-folder entries all read it. Changes apply by themselves: switching a server,
signing in or out, setting or removing a secret, and editing a profile's values
or a server's definition each rewire the clients Bastion keeps current. `CredentialStore` reports a credential appearing or going,
and not one being replaced, so a token refresh rewrites nothing. Sessions already
running keep the servers they started with.

**A Keychain that cannot be read withholds nothing.** Read as "signed out", a
locked keychain would take every working entry out of every client.
`CredentialPresence` therefore uses the listings that throw, and asks both
keychains while a migration is unfinished. A Release build signed without the
keychain entitlement cannot see the installed app's credentials, so it does not
judge by them either.

A client left with no entry at all is remembered as wired (`isWired` reads the
file, which can no longer say so), so its entries come back too. _Remove
Bastion's entries_ clears that.

Fields set by hand on an entry, such as a timeout, go with it and do not come
back.

The pane names what is left out under the entries. A withheld profile gets a row
only if its entry is still in the file, as in a client Bastion has not written
since.

### The servers Bastion did not write

Every key under the root that `isOurs` does not claim is listed, with what it
points at. These are the servers the client starts itself: no Bastion token, no
per-profile write gate, and nothing they do reaches the activity log. Listing
them is the point of the app stated against somebody's actual config.

Claude Code additionally keeps a servers object **per project folder**, and on a
machine that has been using MCP for a while that is where most of the un-migrated
servers live — ninety-eight folders in the file this was written against. Those
get their own card, grouped by folder, because they are a different scope with a
different remedy: a project server is wired for one folder and invisible
everywhere else, which is exactly why they accumulate.

A folder with no `mcpServers` key and a folder with an empty one are **different
statements** and do not collapse into one. The first is a folder nobody has
wired; the second was wired and then emptied.

### Removing one

_Remove…_ on a foreign entry takes out exactly that key, after an alert naming
it, its scope and the backup. It **refuses** any key `isOurs` claims — removing
Bastion's own entries is _Remove Bastion's entries_, which knows about the whole
set, and the two paths must not be able to do each other's job by accident.
Emptying a servers object leaves it `{}` rather than deleting the key.

### Entries Bastion left behind

An entry `isOurs` claims whose `<profile>/<server>` matches no profile that
exists is **stale**, and until 1.21 it was invisible on this pane. It fell
between the two lists: `isOurs` claims it, so the card above does not list it,
and no profile matches it, so it earns no row of its own either. The only remedy
was _Remove Bastion's entries_, which takes out the working ones too.

They come from a profile deleted after a client was wired, and from a second
instance of Bastion writing configs with a different profile set — a Debug build
keeps its own `profiles.json` and shares every client config with the installed
Release app, which is how three `checkro-bastion` entries and a `prod-reddit`
once ended up in the real `~/.claude.json` from a `make builtin` run. `autoWires`
closed that door; this card is for what was already through it.

The _Stale entries_ card lists each one with the profile it points at, and one
button removes all of them in a single write. What it must **not** claim is the
whole of the design, because each of these has a remedy of its own and deleting
the entry would throw away a working one:

| Not stale                                            | Why, and what handles it                                                                                                  |
| ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| Filed under a key the current scheme would not write | A change of key scheme (prefix or format); `merged` drops the old one on the next write, because the endpoint is the same |
| Pointing at a stale host or port                     | `state` reports it as _points elsewhere_ and Configure rewrites it                                                        |
| A profile that is **withheld**                       | The profile still exists. The row says why, and the next write takes the entry out                                        |
| Anything `isOurs` does not claim                     | Somebody else's, permanently                                                                                              |

`serving` is built from **every** profile and not from `forClients` the way
`rewire` reads it, so an entry is never called stale for a profile that exists.

A renamed profile is the other kind of rename, and `merged` cannot see it: the endpoint changes
along with the key. `ProfileStore.rename` names the old id in `retiring`, so each client ends up
with one entry. Fields set by hand on the old entry (`disabled`, a timeout) do not carry over,
because they survive a rewrite only under an unchanged key.

An entry of ours that names no endpoint at all — a bridge entry whose
`--profile=`/`--server=` args cannot be read — is stale too, and listed saying
so. No rewire can ever repair it.

**The button is the only way in, and that is deliberate.** Sweeping these during
`rewire` would mean the instance most likely to get `serving` wrong is the one
doing it unattended: a Debug build reads its own profiles, finds the user's real
entries served by none of them, and is then correct to delete all of them.
Requiring a press keeps that instance out of it. A config with nothing stale
comes back byte-identical, so the write is refused rather than rotating a backup
of a file it had nothing to change in.

**A press is not enough on its own, though, which is the second guard.**
`profilesAreAuthoritative` asks whether this instance's profiles are the ones
these entries were written from, and it is false in a Debug build for the same
reason `autoWires` is. The disagreement runs in both directions at once: on the
machine this was written on the Debug set holds `prod/reddit` and the real one
does not, while `olouv/reddit`, `mgcrea/x` and six more exist only in the real
one — so the Debug instance hides the entry actually worth removing and offers
fifteen working ones in its place, four becoming fifteen.

The card is still drawn there, because a developer exercising the path needs to
see what it found, and because the list is a true statement about the profiles
that instance holds. The button is disabled with the reason under it.
`-trustProfilesForStaleEntries YES` overrides it, for pointing a Debug build at
a config it really did write.

## Writing into somebody else's file

Four properties, because the file is not Bastion's:

1. **Every unrelated key survives.** `~/.claude.json` on the machine this was
   written against holds nine global MCP servers, ninety-eight project blocks and
   seventy-five other top-level keys; Claude Desktop's carries seven entries plus
   `coworkUserFilesPath` and `preferences`. All of it has to come back
   byte-identical from a write that adds one key.
2. **The previous contents are recoverable** — copied to
   `<name>.bastion-backup` first.
3. **A crash mid-write cannot leave a truncated config.** Written to a temp file
   beside the target, then swapped. The result is `chmod 0600`, because it now
   carries a bearer token and did not necessarily before. (A no-op for Codex,
   whose `config.toml` and `auth.json` are both already `-rw-------`.)
4. **A merge is never landed on bytes it was not computed from.** Every write is
   conditional on the file's size and modification date at the moment it was
   read; if either moved, the write is refused and the whole operation runs
   again against the file as it now is — collision check included, since the
   entry that arrived in the window is exactly the one that has to be noticed.

The fourth is a narrower window rather than a closed one, and it is worth being
precise about which failure it removes. A process holding its own copy of the
whole file — Claude Code for the length of a session, the ChatGPT app on launch —
still wins by writing last, and nothing short of a lock neither side takes would
change that. What it removes is Bastion silently dropping a change that landed
while it was reading. The stakes are higher here than for a config full of plain
commands: these entries carry a bearer token, so a lost write does not leave a
server missing, it leaves a client that reaches the endpoint and fails to
authenticate.

The writer takes **bytes**, and the JSON path serialises into it, because the two
formats disagree about everything except this. Asking the backup-and-atomicity
question twice is how the second answer ends up subtly weaker. For TOML the first
property is stronger than "every unrelated key survives": every unrelated
**byte** does, because nothing outside the spliced spans is re-encoded at all.

Bastion declines to write for exactly two reasons, both about a file it does not
own and neither recoverable by trying again: a key it would write is already
taken by an entry it did not write, or two profiles reduce to one key. The second
was unreachable while the prefix was a constant and became reachable the moment
it could be typed by hand; refusing beats writing one entry and leaving the other
profile silently unwired.

Nested writes read-modify-write the two dictionaries explicitly rather than
subscripting through them. Swift dictionaries are value types, and the obvious
`root["projects"]![folder]!["mcpServers"]` chain edits copies — a write that
appears to succeed and changes nothing.

## What asserts what

|                                |                                                                                                                                                                                                                                                                                                                                                                      |
| ------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `make wiring-check`            | The merge, the audit, per-entry state, the foreign listings and single-key removal, against fixtures shaped like the real files. No app, no I/O beyond a temp directory.                                                                                                                                                                                             |
| `make wiring-check` (projects) | The project files for Codex, Grok and agy: no token in any entry, a repository's own file refused, the user's keys kept, a file emptied of Bastion's entries deleted with the folders it created, worktrees found, every exclude line filed in the repository's shared file, and the trusted folders read. On disk, in a temp directory.                             |
| `make wiring-check-real`       | The same properties against **your actual** Claude Code, Claude Desktop, VS Code and Codex configs, dispatching on the file extension the way `ClientWiring` dispatches on a client's format. Read-only: parsed, merged and pruned in memory, then compared. Fixtures only cover the shapes somebody thought of; this covers the ones nobody would have invented.    |
| `make wiring-check` (settings) | The `settings.json` splice (every other byte unchanged, on then off is the original, CRLF kept, comments and duplicate keys refused, symlinks written through, a moved file refused) and Only Bastion's allowlist, state table and key ownership. `wiring-check-real` runs the splice over your real `settings.json` files, read-only.                               |
| `make facade`                  | Load-on-demand end to end against a running Debug build: the listing actually shrinks, search finds a tool and describe returns its schema, a dispatched call is recorded under the **real** tool name, and a write tool is neither indexed nor reachable for a profile with writes off. Scratch profiles of Bastion's own server, so no credentials and no network. |

The TOML half adds its own sections, and they are all the same question asked of
bytes rather than of parsed values: every byte outside our spans is unchanged,
comments survive both directions, a wire is idempotent, a wire followed by an
unwire is the original file, a hand-written entry is never re-rendered, a refusal
never writes, and — over every fixture — **a splice can never write a name
twice**.

`ClientWiringMerge.swift` imports nothing but Foundation and swift-mcp-kit's
`MCPKitWiring` (the splice and the file I/O) precisely so those targets can
compile it beside `scripts/wiring-check.swift` and run the result, which is
the whole test story for a project with no test target. `make
kit-wiring-module` builds the kit's module first, at the version
`Package.resolved` pins, with testing on so the check can read the splice's
spans. Everything
policy-shaped — which clients exist, where their configs live, which key and
which transport each gets — stays in `ClientWiring.swift`, which can keep
importing AppKit.

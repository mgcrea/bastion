# Changelog

Notable changes to this repository. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and every published artifact follows
[semantic versioning](https://semver.org/spec/v2.0.0.html).

The signed macOS app is tagged per release, `app-v1.48.0` being the newest. GitHub release notes
are taken from this file, which is the curated summary.

## [1.48.0] - 2026-12-22

**Your AI clients only load servers they can use.** A server that is off or not signed in stays out of their configs until it works. The server list can also be searched.

### Added

- **Search your servers.** A search field at the top of the main window's sidebar filters the
  server list as you type, by server name or profile. ⌘F puts the cursor in it.

### Changed

- **Clients only get servers they can use.** A server that is switched off, or a profile that is
  not signed in or is missing a credential, no longer stays in your clients' configs to fail at the
  start of every session. Its entry returns by itself when you switch the server on or sign in, without
  anything you had added to it by hand, such as a timeout.

## [1.47.0] - 2026-12-22

**Codex, Antigravity CLI and Grok Build get your real tool list.** They now load tool details on demand by themselves, so Bastion no longer adds a search step of its own. Help also gains Check for Updates….

### Added

- **Help › Check for Updates….** The Help menu checks for a new Bastion at once, as Settings ›
  Updates › Check Now does.

### Changed

- **Codex, Antigravity CLI and Grok Build get the real tool list.** All three now load a tool's
  schema on demand by themselves, so Bastion no longer puts its own search tools in front of
  theirs. For an older version that does not, set Fetches tool schemas itself to No in the
  client's settings.
- **Built with Xcode 27 and the macOS 27 SDK.** Bastion still runs on macOS 26 and later.
- **Updates come through Sparkle 2.11.0**, up from 2.10.1.

### Fixed

- **Load tools on demand names the right tool for a write.** Search results and tool descriptions
  told the model to run everything through `bastion_call_tool`, which refuses writes, so a first
  write often failed and had to be retried. Descriptions now name `bastion_call_write_tool` for a
  write, and search results mark each one.
- **Reloading a connector picks up a remote server's new tools.** With Load tools on demand,
  Bastion kept the tool list it had fetched from a server reached by URL for the whole session,
  so a tool added since could not be found by search. A reload now fetches the list again.
- **A long error in the sidebar wraps normally.** When the window worked out its minimum size, a
  long workspace or gateway error could wrap one character per line.

### Security

- **The embedded Node runtime is 24.24.0**, up from 24.22.3, for Node's December 2026 security
  release. It carries npm 11.21.3.

### Internal

- The in-memory log is a ring buffer, so a full log no longer shifts every row for each new
  call. An experimental compact log table is in the app but stays hidden unless
  `BASTION_RENDER_LOG` is set; `docs/compact-log.md` has the measurements.
- CI builds and releases on the Xcode 27 image, with current major versions of the GitHub
  actions. The JavaScript dependencies are refreshed.

## [1.46.1] - 2026-12-05

**Quieter skills list.** Long-description warnings move out of the skill rows into one line under Shared, the only folder they concern.

### Changed

- **Description warnings, in one place.** A description over the Agent Skills standard's
  1,024 characters loads fine in Claude Code and Grok Build, and only a stricter client
  reading `~/.agents/skills` may skip it. Settings › Skills no longer marks every such skill
  with an icon whose explanation never appeared; the Shared section lists them once, with
  their lengths.

## [1.46.0] - 2026-12-05

**Tick once, every skill follows.** One row of checkboxes now decides which agents see your skills, and a skill can still keep folders of its own.

### Changed

- **One set of skills folders for every skill.** Settings › Skills now opens with a single
  row, "Link skills into", and every skill follows it, so each agent you tick sees the same
  skills. A skill can still have folders of its own, or be switched off, from its row's
  menu, where it shows a tag naming them. Your current choices carry over unchanged: the
  folders most skills were in become the default, and the rest keep theirs. Description
  warnings now sit behind an icon instead of a line on every row. `update_skill` sets the
  default when given no skill id, and `follow_default` returns a skill to it.

### Fixed

- **Skill source order across Macs.** The order of skill sources, which decides which of two
  same-named skills wins, is now kept when another Mac receives them for the first time.
  It could come back in alphabetical order.

## [1.45.0] - 2026-12-05

**Skills where they belong.** A skill source can be limited to the repositories it is for, without a workspace, and skills now reach Grok Build and Antigravity too.

### Added

- **Skill sources scoped to folders.** A skill source can be limited to a set of folders.
  Its skills are linked into the repositories those folders resolve to, and into no global
  skills folder. A release runbook for one app no longer needs a workspace made just to hold
  it. Choose the folders from the source's menu in Settings › Skills, or pass `folders` to
  `upsert_skill_source`.
- **Grok Build and Antigravity skills folders.** Skills can be switched on for
  `~/.grok/skills` and `~/.gemini/config/skills` when those apps are installed.
  When Bastion first sees one of these folders, a skill already linked there stays switched
  on for it.
- **Name a skill source.** `upsert_skill_source` takes a `name`, so a source whose folder is
  called `skills` no longer has to be listed as `skills-2`.

### Fixed

- **Synced settings a Mac learns after an update.** A setting written by a newer Bastion on
  another Mac is now applied once this Mac updates, instead of waiting for the next change
  to it.

## [1.44.0] - 2026-12-02

**Browse tools while their apps are closed.** Bastion remembers what a local Mac app last offered so clients can connect and list its tools while it stays closed. A tool call opens the app in the background.

### Added

- **Saved catalogs for local Mac apps.** Bastion saves each profile’s tool, resource, and
  prompt lists after the app answers. Clients can connect, browse the saved lists, and search
  for tools while the app is closed. Bastion keeps the copy on this Mac and refreshes it
  when the app answers again.

### Changed

- **Open the app when a client needs it.** A tool call, resource read, or prompt request
  opens the app in the background. Describing a tool can start the app early so the call
  waits less. The app still opens on the first connection if Bastion needs a fresh copy,
  such as after the app updates.

## [1.43.0] - 2026-12-02

**Bastion opens the app behind a local server.** When a Mac app such as Carbone or Cadence serves MCP on this Mac and is not running, Bastion can open it when a client connects, then hand the request over once it answers.

### Added

- **Open the app when a client connects.** A server at a loopback address such as
  `127.0.0.1` now offers this on its card. When nothing answers there, Bastion opens the app
  you chose in the background, waits up to 20 seconds for its server, then sends the request.
  Clients that list tools when a session starts, Claude Code among them, open it then. The
  choice is kept on this Mac only and is never synced.
- **The add-server sheet offers the same checkbox.** It is unticked, and suggests the app
  that sent the link.

### Changed

- **Clearer errors when nothing answers at a loopback address.** Bastion says the app is
  probably not open, or that it was opened and its MCP server never answered.

## [1.42.0] - 2026-11-30

**Grok Build reads workspace profiles automatically.** Bastion trusts a folder when it writes Grok Build’s project configuration, so your workspace profile is ready when you open a session there.

### Added

- **Grok Build trusts a folder when Bastion writes its project file.** A session
  then reads that file without a separate trust step. A folder already marked
  untrusted is left that way, and the grant is removed when the project file goes.

## [1.41.0] - 2026-11-29

**Workspace profiles in more clients.** Codex, Grok Build and Antigravity CLI now pick up your workspace profiles in project folders. You can also make a workspace profile available everywhere in selected clients.

### Added

- **Workspace profiles reach Codex, Grok Build and Antigravity CLI.** Bastion sets up
  project configuration for these clients alongside Claude Code. It keeps tokens outside
  the repository, excludes its own config files from Git, and leaves existing project
  configuration alone.
- **Choose where a workspace profile is also global.** Use the globe menu next to a profile
  to make it available in every folder for selected clients, including Claude Desktop.
- **Grok Build has its own client setup.** Bastion writes Grok's configuration directly.
  The bridge also accepts `--token-file` for clients that use it to connect from a project.

### Fixed

- **OAuth refusals are visible in the browser.** The callback page tells you when sign-in
  was refused.
- **Sync preserves held records and encryption keys.** An older version can no longer
  delete a held record, and a first push stops if the local encryption key cannot be read.
- **Custom servers validate their write gate.** Bastion rejects a gate that names a
  variable the server definition does not declare.

### Security

- **A client config holding Bastion's token is never readable by another user, even for a
  moment.** Writing a client's config used to stage the new file at the default mode and set
  0600 only after swapping it in, and a swap hands the new file the old one's mode: a 0644
  `mcp.json` held the new token at 0644 from the swap until the chmod after it. The staged file is
  now created 0600, and an existing config is made 0600 before the swap. From swift-mcp-kit
  1.11.0, which took this from Cupertino.

- **OAuth checks the destinations it contacts.** Token, registration and revocation
  endpoints follow the same internal-address rules as discovery.

### Internal

- The website client list and `llms.txt` cover Grok Build and the expanded workspace support.
- Catalog generation checks the documented server counts and rejects unknown schema keys.
- Live checks refuse occupied ports, and the client wiring check rebuilds its dependency
  after an Xcode update. Keychain account listing now uses a single query.

## [1.40.1] - 2026-11-28

**Shared client configuration code.** Bastion now uses the same client catalog and
configuration file handling as Cupertino, Armada and Drakar.

### Changed

- **Client setup uses swift-mcp-kit's configuration tools.** When Bastion updates
  Codex, it still preserves comments and formatting outside its own entries.

### Internal

- **The Codex TOML splice and the config file I/O come from swift-mcp-kit.** `ClientWiringTOML`
  is gone: the splicer, now `WiringTOML` in the kit, is the same code with this file's fixes
  ported back, and the read, the stamp, the backup at 0600 and the swap are `WiringFile`. The
  client rows' paths, bundle ids and glyphs come from the kit's catalog, which Cupertino, Armada
  and Drakar share. Bastion's own rules (which entries are its, renames, retired profiles, stale
  entries, folder blocks, lockdown) stay here. `make wiring-check` builds the pinned kit's
  `MCPKitWiring` first, with testing on, and passes 612 of 612 against it. swift-mcp-kit goes
  from 1.7.0 to 1.10.1.

## [1.40.0] - 2026-11-27

**Antigravity CLI joins the clients.** Bastion now wires Google's Antigravity CLI with one click,
the eighth client it configures, and agy reaches your servers over loopback with no bridge.

### Added

- **Antigravity CLI is a client.** Configure writes Bastion's entries into
  `~/.gemini/config/mcp_config.json`, the file `agy mcp add` writes to, and agy connects to
  Bastion's URL directly with its own revocable token, the way Claude Code and Codex do. Its own
  `agy mcp disable` keeps working on those entries. Two things to know: any `agy mcp add`,
  `enable` or `disable` rewrites the file readable by every user on the Mac, token included, until
  Bastion next writes it; and the row is the CLI only, since nothing yet shows the Antigravity IDE
  reading that file.

### Internal

- The website's client list and `llms.txt` name Antigravity CLI, and `docs/clients.md` records
  what was measured against agy 1.5.18.

## [1.39.0] - 2026-11-18

**Four more servers, and November's Node fixes.** YouTube, Hugging Face, Google Search Console
and Bing Webmaster Tools join the catalog, and the Node runtime every downloaded server runs on
takes Node's November security release.

### Added

- **YouTube is in the catalog.** Its profiles sign in with Google, and the channel chosen at
  consent is the one every call acts as. Uploads run as resumable background jobs and default to
  private, and metadata edits merge rather than overwrite. With writes off, uploading, editing,
  deleting, thumbnails and playlist changes are hidden, and the sign-in asks Google for read-only
  access.
- **Hugging Face is in the catalog**, as Hugging Face's own remote server. Its profiles sign in
  with Hugging Face or take an access token, and search and read models, datasets, Spaces, papers
  and docs on the Hub. With writes off, the seven tools that create repos, write files, or run
  Spaces, Jobs and sandboxes (the last two billed to the account) are hidden. Which tools it lists
  is set per account at huggingface.co/settings/mcp.
- **Google Search Console is in the catalog.** Its profiles sign in with Google, and read clicks,
  impressions, CTR and position by query, page, country or date, URL Inspection and sitemaps for
  the properties that account can see. With writes off, submitting and deleting sitemaps is hidden,
  and the sign-in asks for read-only access; turning writes on later needs a fresh sign-in.
- **Bing Webmaster Tools is in the catalog.** A profile is your Bing Webmaster API key, which
  reaches every site you have verified there. With writes off, URL and sitemap submission, sitemap
  removal and fetch are hidden. URL submission spends the site's daily quota.

### Changed

- **Updates come through Sparkle 2.10.1**, up from 2.9.6. A download whose server sends no size
  now shows its progress instead of an indeterminate bar, and when Bastion sits in a folder whose
  name has accented characters, an update no longer installs before the app has quit.

### Fixed

- **UniFi Network's write switch says what it turns on**: device restarts, PoE power-cycles,
  guest access, vouchers, client blocks and raw requests. It used to list WLANs, port profiles,
  firewall rules and device adoption, which the server has no dedicated tools for.

### Security

- **The embedded Node runtime is 24.22.3**, up from 24.22.1, for Node's November 2026 security
  release: a TLS server crash reachable from the network, several http2 stream and memory bugs, and
  TLS session resumption or renegotiation changing the server name, with undici, llhttp, brotli and
  SQLite updated. Every server Bastion downloads runs on this runtime, holding its profile's
  credentials. npm stays at 11.19.1.

### Internal

- swift-support-kit moves to 1.27.0 and swift-mcp-kit to 1.7.0.
- The website takes `@mgcrea/feedback-contract` 0.4.0, and `feedback:check` fails the build when
  `APP_SLUG` is not the site's own subdomain, which the feedback Worker now requires.
- `make catalog-check` reads a write gate parsed as `parseBool("GATE", env.GATE, ...)` as a
  boolean.

## [1.38.0] - 2026-11-10

**Sign in to any remote server.** A remote server you add yourself can now sign in with OAuth,
the way Cloudflare and Stripe do, and needs no variable to be added. Product Hunt joins the
catalog.

### Added

- **A remote server you add yourself can sign in with OAuth.** Add Server's remote form has a
  Sign in with OAuth switch, which turns itself on when the address you type advertises an OAuth
  sign-in, and never overrides a choice you made. Each profile of that server then gets a Sign in
  button, as a catalog server's does, and Bastion keeps its tokens in the Keychain. A secret you
  list without marking it required is offered as the alternative to signing in. Agents can do the
  same with `add_custom_server` and `oauth: true`.
- **Product Hunt is in the catalog.** Its profiles sign in with Product Hunt, which takes no API
  key in its place. With writes off, the five tools that start, submit or change a launch, or send
  feedback, are hidden. Product Hunt answers its discovery tools (leaderboard, search, product
  profiles) without an account, but in Bastion they still wait for the profile to sign in.

### Changed

- **A server you add no longer needs a variable.** Add Server and `add_custom_server` refused a
  server with none, so a server that takes no credential, or signs in instead, had to carry a
  placeholder. With Sync with iCloud on, update every Mac: an earlier version sets such a server
  aside, and drops the sign-in switch from a server it saves again.

### Fixed

- **A server that wants a sign-in says so.** When a remote server refuses a profile that never
  signed in and its answer points at an OAuth sign-in, the error now says to sign the profile in,
  or, for a server you added without the switch, to turn on Sign in with OAuth. It used to read
  like a key that had stopped working.

### Internal

- The catalog generator accepts an entry with no variables when it signs in with OAuth, and
  `make unit` checks that an empty list only ever means a system command or a sign-in. The server
  counts in the README, `docs/servers.md` and `llms.txt` are up to date, the README's having been
  stale since thirty-eight.

## [1.37.0] - 2026-11-07

**Only Bastion keeps up with new servers.** A server added to a Claude Code profile outside
Bastion, from another app or with claude mcp add, is allowed about a second later rather than
staying hidden until Bastion next launches.

### Changed

- **Only Bastion follows servers added outside Bastion.** With the switch on, a server another app
  writes into the profile's `.claude.json` (Cupertino switching on a surface, `claude mcp add`)
  was refused by the allowlist until Bastion next launched or its own servers changed, and Claude
  Code left it out of `/mcp` without saying why. Bastion now watches that file and adds the server
  to the list about a second after it lands. Only a list that is missing a server it should allow
  is rewritten: one you edited by hand is left alone, as before, and a write that keeps failing is
  logged once rather than on every Claude Code session.

### Internal

- `make config-watch-check` drives the new config file watcher against real files, written in
  place, replaced atomically and created after the watch began, and runs in CI.

## [1.36.1] - 2026-11-06

**An expired sign-in now asks to be renewed.** When a server such as Cloudflare or Stripe stops
accepting a profile's sign-in, Bastion lets it go and asks you to authorize again, rather than
retrying it on every request.

### Fixed

- **A sign-in the server no longer accepts is dropped, and the profile asks to be authorized
  again.** When a server's token endpoint refuses a refresh with `invalid_grant` (Cloudflare says
  "Grant not found", Stripe "Invalid refresh token"), the grant behind it is gone and no refresh
  can succeed. Bastion kept the dead tokens, so the profile went on reading as authorized, every
  request tried the same refresh again, and clients saw only the provider's wording. Now the
  tokens are discarded, the profile shows as needing authorization, and the error names it and
  says to authorize it again in Bastion. A sign-in completed while the refused request was in
  flight is kept. Any other refusal, such as a server that is briefly down, still leaves the
  tokens in place for the next try.

### Internal

- The README, `docs/keychain.md` and `docs/remote-servers.md` describe the four entitlements and
  the keychain migration as shipped in 1.36.0, rather than as decisions still to make.

## [1.36.0] - 2026-11-04

**Your setup on every Mac.** Sync with iCloud brings your servers, profiles, workspaces and skills
to every Mac on your account, and credentials move to the data protection keychain. Loki joins
the catalog.

### Changed

- **A custom server can no longer declare `PATH`, `HOME`, `NODE_*`, `NPM_CONFIG_*`, `DYLD_*` or
  `XDG_*`.** Each of them changes what code a server runs: `NODE_OPTIONS` loads code before the
  server's first line, and a `PATH` puts another `npm` in front of the bundled one. A custom entry
  could already name only a package or an endpoint, never a command line, and these were the same
  hole by another door. Saving a definition that lists one, or names one as its write gate, is
  refused with the variable's name. A custom server saved with one by an earlier version still
  starts without it, and the log says which it left out. Remote servers are unaffected: their
  variables are headers. `NODE_EXTRA_CA_CERTS`, for a company certificate authority, is
  the one most likely to be missed. Catalog servers are unaffected.

- **Credentials move to the data protection keychain on first launch.** Every profile
  credential, OAuth sign-in, gateway token, the audit signing key and the internal-host list
  move out of the login keychain, each one copied, read back and only then deleted. macOS may
  ask once per item. An item that cannot be read yet stays where it is and keeps working, and
  the next launch tries again. They no longer show in Keychain Access, and going back to
  1.35.0 or earlier afterwards finds none, because they were moved, not copied. They also no
  longer follow Migration Assistant to a new Mac: they belong to this Mac until iCloud sync
  arrives, and on a new one they are entered again.

- **The app carries four entitlements**, after shipping with none: its identity, its team, its
  keychain group and its iCloud key-value store, which the data protection keychain and sync need.
  `make audit` asserts the set is exactly those four, in the file and in the signed app.

### Added

- **Sync with iCloud**, in Settings › General, off by default. Your servers and whether each is
  on, your profiles and their values, your workspaces and your skill sources and choices follow you
  to every Mac signed in to the same iCloud account. A value that names a file, a launch argument
  or a device on one Mac stays on that Mac. A server you added by hand on another Mac arrives
  waiting, and runs only once you allow it on this one; a catalog server arrives ready. Credentials
  are not synced yet: enter them on each Mac. A profile removed on one Mac is removed on the others,
  with its credentials there. If Bastion's data disappears from iCloud, or the iCloud account
  changes, sync pauses and asks rather than deleting anything.
- **Settings › General › Export to the Debug Build**, for working on Bastion itself. It writes
  the Debug build's import file with every profile, its credentials and the gateway tokens,
  after a click; `make dev-clone` can no longer read them from the data protection keychain.
- **Variables whose value belongs to one Mac are marked as such** in the server docs: paths to a
  key file or a kubeconfig, launch arguments, `NPM_BIN`, and every per-profile state path. It is
  the list iCloud sync leaves out, so a path set on one Mac never chooses code on another.
- **Loki is in the catalog**: LogQL log and metric queries merged across streams, labels, detected
  fields, volume, stats and patterns, with results shaped to fit a context window. Read-only: its
  push, delete and ruler endpoints are not wrapped.
- **Apple Ads installs.** It was listed as not published; its package is now on npm, with a
  provenance attestation tying it to its source.

### Internal

- `make sync-check` runs the Debug build end to end against a JSON file standing in for iCloud,
  and `make unit` covers the merge, what each entity carries and the approvals.
  `docs/icloud-sync.md` says what travels, what waits and how the merge decides, with the two-Mac
  test on the signed build.
- `make keychain-selftest` runs the migration on the signed build in a throwaway namespace, and
  `make icloud-probe` proves the keychain and key-value store on it. `make sign` refuses an
  embedded profile that has expired, does not list the signing certificate or does not cover every
  entitlement, each of which otherwise passes notarization and is killed at launch.
  `docs/keychain.md` records the data protection keychain and what moving to it costs.
- Two videos, for workspaces and for 1.35.0's internal hosts, from video-only stages that leave the
  seven plates unchanged.
- The website lists Drakar in More apps, and says what the four entitlements are where it said
  there were none.

## [1.35.0] - 2026-10-31

**Remote servers on your own network.** List a company host reached over a VPN, with the private
networks it may resolve to, and a remote server on it gets through. Prometheus, Grafana and
Langfuse join the catalog.

### Added

- **Internal hosts, under Settings › General.** A remote server had to be on a public host, which
  also refused a company MCP server whose name resolves to `10.x` over a VPN. An entry is the exact
  host name plus the private networks it may resolve to, and every address it resolves to and every
  address the connection lands on must be inside them, over https. Look Up fills the networks with
  what the host resolves to today, the narrowest entry that works. Only 10/8, 172.16/12, 192.168/16
  and fc00::/7 can be listed; loopback, link-local, `localhost`, `.local` and single-label names
  stay refused whatever the list says. An entry covers every port on the host.
- **Only you change that list.** No tool on Bastion's own server reads or writes it and no field of
  a server definition carries it, so an agent can add a server on a listed host but cannot list
  one. It lives in the Keychain rather than in a file another process could edit. Signing in
  follows a URL a server hands back onto an internal host only when that server's own address is
  listed, so a public server cannot point Bastion inward. A server on a listed host is tagged
  internal, in orange, in its pane's header.
- **Prometheus is in the catalog**: PromQL instant and range queries, metric and label discovery,
  alerts, rules, scrape health and cardinality, with results shaped to fit a context window. Basic
  auth or a bearer token for the proxy in front of it. Its admin tools (deleting series, cleaning
  tombstones, reloading the config) appear only with writes on.
- **Grafana is in the catalog**: dashboards and the data their panels show with the variables
  filled in, PromQL and LogQL through its datasources, alerts, rules, silences and annotations.
  With writes on it can save and delete dashboards, create annotations and create or expire
  silences; the destructive tools also ask for `confirm: true`.
- **Langfuse is in the catalog**: traces, sessions, observations, scores, metrics and prompts, built
  for Langfuse v4's events-only mode. One profile can read many projects, from a keys file or a map
  of keys. Every named tool is a read; `LANGFUSE_ALLOW_WRITES` lets its raw request tool write.

### Changed

- **A workspace's sidebar header counts the folders you picked**, not every folder below them that
  Claude Code applies it in, which under a parent folder ran to dozens. The full reach is in the
  header's tooltip, and a workspace that reaches none still says No folders found, in orange.
- **A workspace's page says Applies in, not Written into**, and notes that the entries live in
  `~/.claude.json`, one per folder, with nothing written into the folders themselves.
- **The URL field for a remote server** says a private address is let through when its host is
  listed under Internal hosts.

### Internal

- `make remote-check` asserts the internal-host rule against explicit lists, and `make builtin`
  asserts, against the live tool list and at the source, that no tool reaches it. `make builtin`
  also turns tools-on-demand off for its scratch profile, so it sees every tool.
- The screenshots, the website's captures and its tour video were re-taken for the workspace
  header, and the plates now read 1.35.0.
- `docs/clients.md` records what a workspace writes and what its scan misses, and `PLAN.md` queues
  the workspace sidebar's deferred review findings.

## [1.34.0] - 2026-10-30

**Workspaces live in the sidebar.** Drag a client's servers into a workspace and they reach Claude
Code only in that client's folders, including every folder below them and repositories cloned
later.

### Added

- **Workspaces live in the sidebar.** Once a workspace exists, the server list has a section per
  workspace and an Everywhere section for the profiles every client gets. Drag a server between
  sections to move its profiles, or use Move to on its right-click menu to move one profile of a
  server that has several. A server split between sections shows in each, with its profile names
  beside it. Sections collapse, and stay collapsed.
- **New workspace, under Add server.** It asks for a name and at least one folder, since a workspace
  that reaches no folder would take every profile dropped into it out of every client.
- **A page per workspace** in the main window, with its folders, the folders Claude Code is given,
  its profiles and its skills. Rename and Delete are there and on the section header's menu.
- **A Scope menu in the profile editor** puts a profile in one workspace, or in none.

### Changed

- **A workspace now reaches the plain folders between its folder and the repositories below it.**
  Claude Code applies a block outside git to that exact folder only, so a session started in, say,
  `~/Projects/rgis/rgis-ai` got none of the workspace's servers. It does now.
- **A repository cloned under a workspace's folder gets its servers within seconds**, without
  pressing Rescan. Bastion watches the workspace folders and rewires when a repository appears or
  disappears below them.
- **Settings → Workspaces is gone**; everything it held is on the workspace pages.
- **A custom server at an address on this Mac is tagged local, in blue**, rather than custom, in
  its pane's header.

### Internal

- The screenshots, the website's captures and its tour video were re-taken for the sidebar's
  workspace sections, and the plates now read 1.34.0.
- The design and plan for workspaces in the sidebar are in `docs/superpowers/`.

## [1.33.0] - 2026-10-30

**Yahoo Finance can read its cookie from a file.** A profile can point Yahoo Finance at a file
holding the cookie header of a signed-in tab, instead of pasting the value, and the session it
renews now outlasts a restart.

### Added

- **Yahoo Finance takes its cookie from a file.** From 0.7.0 the server reads
  `YAHOO_FINANCE_COOKIE_IMPORT_FILE`, the path of a file holding the same cookie header
  `YAHOO_FINANCE_COOKIE` takes, at startup. Set one or the other, not both. A missing or empty file
  stops the server with an error naming the path. Cupertino's Safari server can write that file from
  a signed-in tab. From 0.6.0 the session Yahoo renews is kept in that profile's own folder, so it
  survives a restart.

### Internal

- The website's tour loop moved from under the hero to the top of the app's captures.

## [1.32.0] - 2026-10-28

**Large servers load their tools on demand.** In Cursor, VS Code, Codex and LM Studio, Bastion now
swaps a big server's tool list for search, describe and call by itself, so each connection costs
far fewer tokens. The per-server picker is gone.

### Changed

- **Loading tools on demand is on by default, and Bastion decides which servers it applies to.**
  The per-server Default/On/Off picker is gone. Every server goes through the size check that
  already existed: a listing is replaced by Bastion's search, describe and call tools only when it
  has at least twice as many tools as they are, and costs at least twice as many tokens. So App
  Store Connect's listing is replaced and Context7's two tools are not, and a server that grows
  past the bar starts being fronted with nobody touching anything. The one switch left is in Settings ›
  General.

  On a Mac where that switch was never touched, it is now on. Claude Code and Claude Desktop are
  unaffected, because they load tool schemas on demand themselves and Bastion never fronts them.
  Cursor, VS Code, Codex and LM Studio are, and the trade is the one the switch has always carried:
  their per-tool approval rules then see `bastion_call_tool` for a server's reads and
  `bastion_call_write_tool` for its writes, rather than each tool. Turn the switch off in Settings ›
  General, or set a client to "defers schemas" in its own pane, to keep the full listings there.
  Anybody who had turned the switch off keeps it off.

  A choice made per server before this release is dropped, on or off. Bastion's own MCP server
  follows: `list_servers`, `get_server` and `list_profiles` no longer report `lazy_tools`,
  `status` reports the switch instead, and `upsert_profile` refuses a `lazy_tools` argument and
  says where the switch is rather than ignoring it.

### Fixed

- **A failing server's red mark lines up with the green dots.** It sat a few points off the dots in
  the sidebar rows around it. Every status mark there now centres on one column.

### Internal

- The website's context section and `llms.txt` say tools load on demand by default.
- `make screenshots-capture SHOT_SCREENS=<id>` re-captures one plate and leaves the others in place.

## [1.31.0] - 2026-10-25

**A failing remote server now shows red.** When calls to a remote server start failing, the
sidebar, the menu bar and the Activity pane turn red and say why. Bastion's embedded Node runtime
also moves to 24.22.1 for October's security fixes.

### Added

- **A server on this Mac looks like one.** A remote server at `127.0.0.1` or `::1` shows a computer
  in the sidebar, labelled "Endpoint on this Mac", rather than the cloud of a server somebody else
  runs.

### Fixed

- **A remote server whose calls fail no longer shows green.** Bastion counted a remote server as
  running for as long as it held a session with it, so a profile whose refresh token the vendor had
  revoked read green while every call through it failed. A failed exchange now turns the server's
  sidebar row, its profile, its Activity row and its dot in the menu bar red, with the reason, and
  the next call that is answered turns them back.

### Security

- **The embedded Node runtime is 24.22.1**, up from 24.20.0, for Node's October 2026 security
  release: an out-of-bounds write in the Brotli decoder, three ways around TLS hostname and IP
  checks, and HTTP keep-alive response confusion, with undici, OpenSSL and the CA bundle updated.
  Every server Bastion downloads runs on this runtime, holding its profile's credentials. npm moves
  to 11.19.1.

### Internal

- The release pages, cards and share text keep a `*` or `_` inside a code span, where `*.json` had
  come out as `.json`.
- `make revocations` writes revoked licence ids with the same Swift escaper as the other generators,
  so a control character in one can no longer produce Swift that does not compile.
- The rule for which listed tools are writes, the tool-listing size and the client-config overlay
  each live in one place, and the server page has one removal dialog instead of three.
- A design for answering long calls as MCP tasks, a competitive brief, and a note that Claude
  Desktop's third-party mode takes remote servers directly.

## [1.30.0] - 2026-10-16

**Manage a server from the sidebar.** Right-click any server in the sidebar to edit it, switch it
off or remove it, without opening its page first.

### Added

- **A right-click menu on each server in the sidebar**, with Edit…, Enable or Disable, and Remove
  Server…. Each item appears only where the server's own page offers it: Edit… on a server you
  added yourself, Remove Server… on anything but Bastion's own server. Removing still asks first,
  and says what goes with the server: its profiles, their credentials in the Keychain and its
  downloaded code.

## [1.29.0] - 2026-10-15

**Rename a profile, and let Shopify write.** A profile can take a new name and keep its credentials,
sign-ins, workspaces and history, with every wired client following. Shopify can now write behind
the writes switch, and Shopify Dev joins the catalog.

### Added

- **Rename a profile.** Rename… on a profile's row, and `rename_profile` on Bastion's own server,
  give a profile a new name. Its credentials and OAuth sign-in, the state its server keeps (a
  child's own login, its callback port), its workspaces and its usage history move with it, and
  every client Bastion configured is rewired to the new endpoint. The client's tool names change
  with the entry, so permission rules naming the old ones stop matching. The audit log keeps the
  old name, since its lines are hash-chained.
- **Shopify can write, behind the writes switch.** From mcp-shopify 0.7.0, a profile with writes on
  can set and delete metafields, update a product's and its variants' content, and adjust or set
  inventory. None of these deletes a product. `SHOPIFY_ALLOW_RAW_MUTATIONS` adds
  `shopify_graphql_mutation`, which runs any mutation the app's access scopes allow, deletes and
  refunds included. The switch decides which tools the server offers, not what the credential can
  do, so grant `write_*` scopes only to an app whose profile is meant to write. A server still on
  0.6.0 stays read-only.
- **Shopify Dev is in the catalog**: the server from Shopify's AI Toolkit that searches shopify.dev
  and validates generated GraphQL, Liquid and UI code, with no credential. It reports usage to
  Shopify by default, and its profile offers `OPT_OUT_INSTRUMENTATION` to stop that.

### Internal

- The website's tour video plays at a calm pace, gliding in on what each caption names and back
  out before the next cut, and loops without a blink.

## [1.28.0] - 2026-10-13

**Claude Code can be held to Bastion's servers.** A switch on each Claude Code profile blocks the
MCP servers that plugins and claude.ai connectors add, and keeps Bastion and the ones you set up.
Remote servers and client wiring are sturdier too.

### Added

- **Only Bastion.** Each Claude Code client's pane has a switch that writes
  `disableClaudeAiConnectors` and an `allowedMcpServers` list into that profile's `settings.json`:
  Bastion's endpoint, plus every server already in its `.claude.json` that Bastion did not write.
  Servers added by plugins (the ones synced from a claude.ai account included), claude.ai connectors
  and a repository's `.mcp.json` are then filtered out. Only those two keys change, the rest of the
  file is kept byte for byte, a backup is written first, and a file with comments or a trailing
  comma is left alone. Entries you add to the list by hand stay. The list is refreshed when a
  server is added or the port moves, and lifted when the client is unwired; turning it off removes
  only what Bastion added, and asks before discarding a hand edit. It is hygiene rather than a
  boundary: a project's own settings can widen the list. `set_client_lockdown` on Bastion's own
  server does the same, and `list_clients` reports each Claude Code row's state.

### Changed

- "Measured …" in a remote server's pane dates from when its context figure last changed, as it
  already did for a server Bastion runs, rather than from the last call.

### Fixed

- **A first call can no longer outrun turning writes off.** A call racing the edit could start the
  server from the old profile and keep writes on for up to 30 minutes. Turning a profile's capture
  off, or a server's _Load tools on demand_, likewise reaches a server that is already running
  instead of waiting for its idle stop, so a running server no longer goes on logging arguments and
  results.
- **Editing a custom server keeps what the form does not show.** A server handed over by
  `bastion://add-server` lost its list of write tools, so those were forwarded with writes off; a
  server set to load its tools on demand went back to Default; and the edit reached a running
  server only after a relaunch. The _Write gate_ field is now offered only for a server Bastion
  runs, since a remote one has nowhere to put it.
- **Remote servers recover from an expired session or token on every request.** After an upstream
  session expired, every read on a writes-off profile was refused with "writes are off", and a
  token revoked before its expiry broke the profile even with a refresh token held. A refresh token
  is now sent only to the authorization server that issued it, a token whose `expires_in` arrives
  as a string is refreshed before it expires, a lowercase `bearer` challenge is read, and an OAuth
  sign-in no longer times out behind a browser's idle speculative connection.
- **Client wiring.** `~/.claude.json` is no longer reformatted, and its backup replaced, on every
  launch. A workspace-scoped profile's rewire keeps a server you disabled disabled and keeps your
  timeout, as the global block already did. A repository reached through a symlink is filed under
  its real path, where Claude Code reads it. Two workspace-scoped profiles that would share a key
  in a folder are refused rather than taking turns. A string with a CRLF or DEL no longer writes an
  invalid Codex `config.toml`.
- **Moving between two servers or two clients builds a fresh pane.** A profile editor open on one
  server could survive a menu bar reveal of another and save its fields there.
- **A crashed server is no longer counted as running.** Opening its profile editor restarted it,
  `list_servers` reported it running, and a failed handshake could hold off an update's relaunch.
- `list_profiles` no longer returns a value typed before its variable became secret.
- A gateway port outside 0–65535 in Settings is read as unset; it crashed every launch.
- A latency percentile is never reported above the maximum beside it.
- Stats and a server's pane say three Bastion tools, or four where a server's writes can be told
  apart, rather than always four.

### Internal

- Screenshots are captured with wallpaper tinting off, so the goldens no longer carry one Mac's
  desktop; every plate was re-accepted, and the licence plate gained the Skills row it predated.
- The Swift generators spell control characters as Swift does, and the changelog parser refuses a
  bullet written before any `###` heading instead of dropping it from every rendering.
- `make dev-clone` keeps the Debug profiles when a tree copy fails part way, and
  `wiring-check-real` tests project blocks through the function the app actually calls.
- The website no longer calls every remote server's dialect a seed, and drops two config exports
  nothing read.

## [1.27.0] - 2026-10-09

**Other apps can hand their MCP server to Bastion.** An app on this Mac can now offer Bastion the
MCP server it runs, and Bastion adds it only once you confirm, with its token kept in the Keychain.

### Added

- **A server another app hands over.** An app serving MCP on this Mac can open a
  `bastion://add-server` link (swift-mcp-kit 1.2's `BastionLink`) to offer Bastion its endpoint and
  bearer token. Nothing is added until a sheet shows which app asked, the endpoint, the URL it
  replaces when the server is already listed, and which of its tools change data; you pick the
  profile (`local`, or the server's existing one) and whether writes are allowed, off by default.
  The token goes into the Keychain and is sent as `Authorization: Bearer`. Only `127.0.0.1` and
  `[::1]` endpoints are accepted, and a link cannot take the name of a catalog server or Bastion's
  own, or replace a server that runs a package.

### Changed

- **Yahoo Finance's writes switch covers portfolios and trades.** From 0.5.0 the server opens
  create, add, remove and delete to manual portfolios and adds tools to record, edit and delete
  trades, all behind the same switch, which the profile editor described as covering watchlists
  only. Removing a position or a portfolio that holds lots or transactions is refused unless the
  call asks for that history to go with it.

## [1.26.0] - 2026-10-06

**Yahoo Finance watchlists, behind the writes switch.** Yahoo Finance can now change a signed-in
account's watchlists, and Bastion keeps those tools hidden until a profile turns writes on. The menu
bar panel now gets out of the way of the window it opens.

### Fixed

- **Yahoo Finance's watchlist tools are writes.** The server's newer versions add four tools that
  change a signed-in account's watchlists (create, add, remove and delete), and the catalog still
  described it as having nothing it could change: on 0.3.0 they ran as reads, without confirmation,
  and from 0.4.0 no profile could turn them on. They now follow the profile's writes switch, and
  need the cookie of a signed-in finance.yahoo.com tab; the crumb is derived from that cookie, so it
  rarely needs setting.
- **The menu bar panel closes when it opens a window.** Settings, Logs, About, What's New, a
  server's row and the licence notice's key button could each leave the panel open over the window
  they had just opened, since opening one of the app's own windows never closes it. The server rows
  also highlight under the pointer, where they used to give no sign of being clickable until the
  click.

### Internal

- The What's New pane and its unread badge are swift-support-kit's shared ones (1.20), which Armada,
  Cupertino and Cadence already use; `Changelog.swift` now holds only the generated notes.
- `make` fails on a goal that names a directory rather than reporting nothing to do, every
  documented target is phony, and `make format-swift` covers `apps/apple/Shared`.

## [1.25.0] - 2026-10-04

**One set of Agent Skills, linked into every client.** Bastion links the skills in folders you
choose into Claude Code, Codex, Cursor and the other clients that read them, and leaves alone what
it did not create. Client wiring and supervision are safer too.

### Added

- **Skills.** Settings → Skills links Agent Skills from folders you choose into `~/.agents/skills`
  (Codex, Cursor, VS Code Copilot, Gemini CLI and others) and every Claude Code config folder, or,
  per workspace, into each repository's `.claude/skills` and `.agents/skills`. Bastion only ever
  creates symlinks and never writes into a source; anything it did not create is left alone and
  shown, a repository link another tool made into a source included, and broken links it owns are
  removed. Repository links are kept out of git through `.git/info/exclude`. A description over the
  Agent Skills standard's 1,024 characters but within Claude Code's 1,536 is still linked, with a
  warning that clients reading `~/.agents/skills` may skip it. Claude Desktop's pane lists the
  account skills synced to this Mac and exports a ZIP for any that are missing. Five new tools on
  Bastion's own server manage the same.
- **Yahoo Finance is in the catalog**: prices, fundamentals, financial statements, holders, options,
  news and analyst ratings, with no account or key, and nothing it can change. Apple Ads is listed
  too, marked not published until its package is.

### Fixed

- `-autoWireClients YES` now turns automatic wiring back on in a Debug build; it was ignored.
- **A store file that will not decode is kept, not emptied.** The server list, profiles, skills
  and workspaces each keep a `.unreadable` copy and refuse to save over it, and client wiring stands
  down until it reads again, so one bad edit no longer costs the whole list.
- **A rewire changes only what Bastion owns.** It replaces the keys Bastion writes in its own
  entries and leaves the rest of each entry alone, writes through a symlinked config instead of
  replacing the link, reads a config that is empty mid-write again, and never replaces a client
  token the Keychain failed to read. A Codex `config.toml` shape the splice would corrupt is
  refused rather than rewritten. `-trustProfilesForStaleEntries YES` is now read.
- **Supervised servers.** A child that fails its handshake, or is stopped, is sent SIGKILL if it
  outlives a grace period, so none is left running; a server that keeps crashing is restarted with
  a growing backoff after one immediate retry; frames from concurrent clients no longer interleave
  on a child's stdin; a client's cancel reaches the child under the id the child was given; stderr
  is redacted line by line; and a streamed reply sends no progress after its result.
- **Writes off holds on a fresh server.** A `tools/call` that arrives before the server's tool list
  was ever fetched is judged against the catalog, and refused when the catalog cannot be read.
- **Remote servers** refuse a reply whose peer address was never observed, and one that was stopped
  no longer starts a request.
- **Bastion's own server.** `add_custom_server` refuses a catalog id, or an id profiles already hold
  credentials for, and `server_stats` totals count only the servers asked about.
- **The audit log** verifies as truncated, not tampered, once retention has pruned its oldest
  segments. Retention applies at launch and when the setting changes, a torn last record no longer
  breaks the chain, a reply that arrives late is still recorded, queued records are written before
  quit, and the export is the text that was hashed.
- **Skills.** Repository links are kept out of git in submodules and worktrees too, a link to a
  skill that became invalid is kept and shown instead of removed, a link another tool re-pointed
  while Bastion was applying a change is put back rather than replaced, and a skill's ZIP leaves
  `.git`, `.env` and other hidden entries out.
- A licence key a mail client wrapped across lines is accepted, an OAuth sign-in keeps waiting when
  a stray request reaches its callback, the Log pane follows new entries, the chat drops whole turns
  when it trims its history, a stuck update check clears, and relaunching to update stops the
  gateway first.

### Internal

- The API revokes, on fulfilment, a licence refunded before it was issued, and does not mail it;
  a dispute inquiry no longer revokes; a free checkout is fulfilled; an event claim a dead Worker
  abandoned is taken over after five minutes; and a `CURRENT_MAJOR` the app cannot read fails the
  config check. Apply migrations 0003 and 0004 before deploying it. The test environment now has
  its own Worker and database at bastion-api-test, and pins its own test-mode price, so a rehearsal
  refuses another product's sale as production does and never reaches the live Worker.
- `make revocations` renders against the real `Revocations.swift` declaration and revokes every
  licence the test environment minted, and its `--check` fails on a release tag without a token.
- CI refuses pre-release tags, runs skills-check and remote-check, and drops the signing keychain
  and API key before any third-party code runs. The signing secrets live in a `release`
  environment only `app-v*` tags can read, and the revocations check runs as its own job where its
  token is. `make sign` fails when any signature does, and
  `make node` pins the runtime tarball's digest.
- The website's HSTS header no longer asks for preloading, which bastion.mgcrea.io cannot have.
- builtin-check and facade-check pin the settings they depend on, `make smoke` passes on any
  server, and a demo capture never writes, deletes or reads the developer's real state.
- `make dev-clone` also copies the workspaces and the Settings window's values into the Debug
  build, and cuts its `dev.json` down to the node runtime, so `make run` serves what the installed
  app does; a Debug build now runs its servers from such a `dev.json`.
- The website has a changelog, with a page and a social card for each release, built from this
  file, and a twenty-second tour of the app under the hero, rendered from the screenshot captures.

## [1.24.0] - 2026-09-26

**Xcode's own MCP server, shared by every client.** Xcode 26.3 and later ship an MCP server that
builds, runs and tests a project. Bastion now runs it behind one approval in Xcode, and with writes
off it cannot edit the project or run arbitrary code.

### Added

- **Xcode is in the catalog.** Xcode 26.3 and later ship their own MCP server, `xcrun mcpbridge`:
  read and edit a project, build, run and test it, render previews, and drive a simulator or device.
  Bastion runs and supervises it like any other server, with nothing to download. Xcode asks you to
  approve the agent the first time it opens a project, and behind Bastion that agent is Bastion
  itself, so one approval covers every client. With a profile's writes off, the tools that change
  a project on disk or run arbitrary code (`RunCodeSnippet`, `InvokeDebuggerCommand`) are hidden;
  building, running and testing stay available.
- **A third kind of server: a command that ships with the Mac.** Catalog entries can now name a
  program directly under `/usr/bin`, with fixed plain-word arguments. Only the catalog can: a custom
  server is still an npm package or a URL, so nothing a person types and nothing a client sends can
  name a command line.

### Fixed

- **The website no longer lists Playwright, Supabase, Netlify and Apify as read-only.** They gate
  writes by tool name, which the site's copy of the rule did not count. The server detail pane now
  describes that gate for them too, where it used to only for remote servers.

### Internal

- The website spells the catalog's size out again: the list of number words stopped at thirty, so
  the heading had been showing digits since the catalog passed it.
- The website's `llms.txt` describes Workspaces, the bridge clients and load-on-demand, and the
  privacy page now says that installing a server or checking one for an update reaches npm, on a
  press and never on a timer.
- The website's OG image is rendered at the 1200×630 its head declares, its nav and footer links
  work from any page, and it takes Astro 7.3.4, TypeScript 6.0.3 and Wrangler 4.136.3. CI now fails
  when the site's `APP_VERSION` and the app's `MARKETING_VERSION` disagree.

## [1.23.0] - 2026-09-22

### Added

- **Workspaces scope profiles to folders.** A workspace is a set of folders and the profiles that
  belong there. A profile in one is left out of every client's global list and written into Claude
  Code's per-folder project blocks instead, so a session in an `rgis` repository sees the `rgis`
  servers and nothing from another account. A folder inside a git repository means the whole
  repository, its subfolders and its worktrees, which is how Claude Code itself files project
  blocks; a parent folder is expanded to every repository below it. Managed in Settings →
  Workspaces, or with the new `list_workspaces`, `upsert_workspace` and `remove_workspace` tools.
  Claude Code only for now.

### Fixed

- **Usage stats count what you asked for, not what the client's SDK sent on its own.** The
  handshake and listing methods a client sends by itself on every connect (`initialize`,
  `tools/list` and the other listings, `ping`, `logging/setLevel`) were recorded as calls, so
  `tools/list` topped every ranking, the call totals measured how often clients reconnected, and
  the median latency was mostly that of a cached listing. They are no longer recorded, and days
  already on disk are filtered when read. The per-client totals have no method to filter on, so
  they keep counting old handshakes until those days age out of the window.

### Internal

- `make dev-clone` also carries each client's gateway token into the Debug build, so editors keep
  working when the Debug build is the one on the gateway port.
- The website no longer loads the Cloudflare analytics beacon twice, and its CSP now allows the
  one the edge injects, which it had been refusing on every page. It also takes
  `@mgcrea/feedback-contract` 0.3.0, which knows about Bastion.

## [1.22.0] - 2026-09-18

### Added

- **Claude Code's other config directories are offered as clients of their own.** Claude Code reads
  `CLAUDE_CONFIG_DIR`, so one Mac can run several profiles side by side with separate server lists —
  and Bastion knew about exactly one of them, `~/.claude.json`. The other was left to be kept in
  step by hand, which meant copying entries between files and inheriting the first profile's token
  with them: one revocation signed out both, and nothing on screen said the second had fallen
  behind. Bastion now finds `~/.claude-<name>` directories and gives each a row with its own
  gateway token, its own audit trail and its own Configure button. Detection is a switch in
  Settings, beside a list for a config directory that lives somewhere no scan would look. The
  default profile's file is deliberately not discovered but named outright, because Claude Code
  keeps it _outside_ its config directory — `~/.claude.json`, not `~/.claude/.claude.json`, and the
  latter does exist, holding first-run bookkeeping and no servers at all.
- **A config directory Bastion has not written is left alone until you ask.** Automatic rewiring
  decides what is wired by looking for entries shaped like Bastion's, and never at the token — so a
  second Claude profile filled in by copying entries out of the first passes that test without
  Bastion having touched the file. Such a row is now kept out of automatic updates until Configure
  has been pressed on it once, and says so. Pressing it renames the entries to the current scheme
  in place, issues that profile its own token, and leaves a backup beside the file. Clients with a
  single config file are unaffected.

### Fixed

- **A window resize could take the app down.** AppKit's frame autosave writes from inside the
  `setFrame` that prompted it, so a resize SwiftUI drives itself meant writing to `UserDefaults` in
  the middle of the window's own layout pass — and that write was enough to abort the process.
  Persisting posts `NSUserDefaultsDidChange`, SwiftUI's `@AppStorage` observer reads it as a
  settings change and dirties the hosting view, and the constraint update that follows lands inside
  the layout pass still running; AppKit throws rather than re-enter, and nothing catches it. It
  needed no bad frame and no bad window — one `@AppStorage` anywhere in the app was fuel enough.
  Window frames are now restored with `setFrameUsingName` and written back on a turn of their own,
  and only for a resize or a move you performed. A frame remembered by an earlier version still
  restores.

### Internal

- `make dev-clone` copies the installed Release app's servers, profiles and secrets into a Debug
  build, so development happens against the setup actually in use. The two builds stay isolated by
  bundle identifier — separate Application Support directories and separate Keychain services — and
  this copies across that line once when asked rather than removing it: the server list moves as a
  file, the downloaded packages are cloned with `clonefile(2)`, and the profiles go through the
  `import.json` path the Debug build already has, which is what routes each secret into the Debug
  Keychain. OAuth token sets are deliberately left behind, because a refresh token is frequently
  single-use and copying one risks rotating it out from under the installed app.

## [1.21.0] - 2026-09-18

### Added

- **Entries Bastion left behind can be cleaned up without unwiring the client.** An entry Bastion
  wrote for a profile that no longer exists went on sitting in the config, sending requests the
  gateway refuses, and it was invisible on the client pane: `isOurs` claimed it, so it was not
  listed among the servers Bastion did not write, and no profile matched it, so it earned no row
  either. The only remedy was _Remove Bastion's entries_, which took out the working ones too. A
  **Stale entries** card now lists each one with the profile it points at, and one button removes
  all of them in a single write. It stays narrow on purpose: an entry filed under an older key is a
  rename, one pointing at a stale port is _points elsewhere_ and Configure rewrites it, and a
  profile whose server is merely switched off still exists — none of the three is touched. Removal
  is a button rather than something Bastion does on its own, because the instance most likely to
  misjudge which profiles exist is a second copy of Bastion, which is where these came from — and
  for that same reason a Debug build, which keeps its own profiles and shares these configs with
  the installed app, draws the card but refuses the removal.

## [1.20.0] - 2026-09-17

### Added

- **A server running on this Mac can be added as a remote server.** A remote URL had to be https to
  a public host, which shut out an MCP server you run yourself on this Mac over plain http. A URL
  typed with the literal `127.0.0.1` or `[::1]` is now accepted over http or https, on any port but
  Bastion's own gateway. The credential never leaves the machine, so the reason for https does not
  apply. It stays narrow on purpose: `localhost`, the rest of `127/8` and any name that resolves to
  loopback are still refused, because a name can be rebound and a literal cannot. Typing
  `localhost` gets a message pointing at `127.0.0.1` instead. The same rule applies to
  `add_custom_server`, whose description now says so.

## [1.19.0] - 2026-09-16

### Added

- **Launch at login**, at the top of Settings ▸ General. Until now nothing started Bastion when you
  logged in, so a client configured with a URL found nothing listening until somebody opened the
  app; one that launches its own bridge still starts Bastion on demand either way. The choice is
  kept apart from what macOS reports, so an update that drops the registration has it put back on
  the next launch. A copy running from outside Applications says why it cannot be added instead of
  registering a path that will vanish, and one waiting on your approval in System Settings says so.

### Fixed

- **An npm install could hang with nothing left to wait for.** The installer read npm's output until
  the pipe closed, and the pipe stays open for as long as anything holds its write end — so a
  lifecycle script or a git dependency fetch that outlived npm kept the install spinning after npm
  itself had exited, where the timeout could not reach it. Reading now stops once npm is gone and
  its output has gone quiet, and an install that times out escalates to killing npm if it ignores
  the request to stop.

- **A custom server at an `http://` URL was refused as a bad npm package name.** Only `https` URLs
  were recognised as remote, so anything else fell through to the npm branch with an empty package
  name, and the error was about the wrong transport entirely. Any URL is a remote server now, and a
  non-https one is refused for what it is. A URL field that is not a URL at all gets its own message.

- **A stdio client could wait forever for Bastion to start.** When the app is not running, the
  bridge a client launches opens it and waits; nothing bounded how long `open` itself could take, so
  a wedged LaunchServices or a first-launch prompt nobody could see left the client showing a server
  that never starts. `open` gets ten seconds now, after which the bridge goes on waiting for the
  gateway the way it always did.

### Changed

- **Settings groups its sidebar into three sections**, as Cupertino and Armada do: General and
  Activity; What's New, Updates, About and Help; then Licence on its own.

### Internal

- The app and the bridge build under Swift 6 with strict concurrency checking. JSON crossing an
  actor boundary travels in a `SendableJSON` wrapper, and the check turned up one real bug: the
  gateway token cache's lock closure captured the variable rather than the map it had just built.

- The licence Worker claims each Stripe event and each send before handling it, so overlapping
  webhook deliveries cannot mint or mail twice; refuses to run with a missing or malformed secret;
  answers permanently unparseable events 200 so Stripe stops retrying; and checks revocation on
  `/thanks`, which was still handing out a refunded key.

- `make appcast` verifies the update signature it just made against the `SUPublicEDKey` in the
  built app before writing the feed, and the Sparkle notes and the GitHub release body both select
  the tagged version's section instead of whatever is first in this file.

- CI defaults to a read-only token, pins pnpm's action to a SHA, and deploys the website only after
  the API it talks to. swift-format's toolchain is asserted by Swift version against a list.

- swift-support-kit moves from 1.5.0 to 1.8.0, for the `LoginItem` and `LaunchAtLoginSection` that
  launch at login is built on, shared with Armada and Cupertino.

- The website cross-links Armada beside Cupertino, sends `Cross-Origin-Opener-Policy: same-origin`,
  and marks the 404 page `noindex`.

- `DemoSeed.version` is `1.19.0`, re-accepted across the plates.

## [1.18.0] - 2026-09-14

### Added

- **A Stats pane, and the number nobody could see.** Every server pane already quoted its own tool
  list cost, and each one looked survivable alone; nothing added them up. The new pane ranks what
  each server costs a client on every connect, says what the write gate and loading on demand keep
  out of a context, and then — under a time range, because the two are different kinds of fact —
  shows calls, failures, response times and restarts over the last 7, 30 or 90 days. `ServerDetail`
  and `ClientDetail` grew the same figures scoped to one server and one client.

- **A usage rollup, on disk and on by default.** Per day, per profile and per tool: how many calls,
  how many bytes came back, how long they took, how many failed, how many times a server restarted.
  Counts only, with no arguments, no results, no resource paths and no identifiers — which is what
  lets it be on by default where the activity log is not. Tens of kilobytes a day on a busy machine,
  kept ninety days, never uploaded. Settings ▸ Activity turns it off and deletes the file.

- **`server_stats`**, a built-in tool returning the same figures for the calling profile, scoped the
  way `recent_activity` is and held to the same 16 KB reply budget. `status` gained one key saying
  whether counting is on and how much history stands behind it.

- **Adding or removing a profile updates every client already wired to Bastion.** A client's config
  used to be written only by _Configure_ and the `wire_client` tool, so a profile added anywhere
  else left every client holding the previous list with nothing on screen to say so. A client
  Bastion was never configured into is still left alone, and a rewrite that cannot land — a
  read-only file, somebody else's entry in the way — is logged rather than failing the save. The
  Clients pane goes on reporting what each file actually holds.

- **Click a server row in the menu bar to find its profile.** The panel lists what is running as
  `<profile> / <server>`; a click opens the main window on that server, scrolls the profile's row
  into view and lights it briefly.

- **A Help pane in Settings, and an About pane with more in it.** Bastion lives in the menu bar, so
  the Help menu's links only existed while a window happened to be open; they have a pane of their
  own now. About gained the app icon, the System and Model rows, and a button that copies all of it
  for a bug report.

### Fixed

- **A second profile of a server renamed the first one's entry in every client config.** The key
  was a bare `<server>` until a second profile appeared, at which point both grew the profile name —
  and nothing rewrote the configs already holding the old one, so the new profile stayed invisible
  to every client until _Configure_ was pressed again. Every key is `<profile>-<server>` now, even
  for a server with one profile, and configs written under the old scheme are renamed in place on
  launch. The key is part of every tool name a client shows, so `mcp__shopify__…` becomes
  `mcp__prod-shopify__…` — worth knowing if a client's permission rules name the old one.

- **A profile name ending in a space could not be saved, and the sheet did not say why.** Saving
  already trimmed the name, but the Save button and the missing-values line judged the raw field, so
  a pasted handle with a trailing space left Save disabled with nothing on the sheet to explain it.
  All three judge the trimmed name now.

- **The EULA said the audit log is never written to disk.** That was true of the in-memory activity
  log the sentence was written about, and not of the durable audit log, which is off by default and
  writes under Application Support once turned on. §7(c) describes the two separately now, and the
  privacy page, `llms.txt` and the website's screens section, which carried the same sentence, were
  corrected with it.

- **A refused tool call was recorded as a success.** A failure reaches the gateway either as a
  JSON-RPC `error` or as a result carrying `isError: true`, and the cheap pre-filter on the
  legacy-era path looked for the first spelling only — `isError` contains no lowercase `error`. Tool
  refusals are counted as failures now, and `make unit` holds the casing.

- **The client pane's context bill claimed "about" for a figure it could not claim that for.** A
  listing read one page at a time makes every total built from it a floor. `partial` was read only
  as a trigger for the facade and never reached the sentence, which now says "at least" and fades
  the bar out rather than ending it.

### Changed

- **Wording, in nine places, because a new file writes to disk by default.** "Nothing recorded is
  written to disk unless you ask for it" was true of the activity log and was read as being about
  the app. It is now "no arguments and no results", in the EULA, the README, `docs/servers.md`, the
  privacy page, two website components, `llms.txt`, the Log pane's own footer and the profile
  sheet. The EULA's §7(c) has a third paragraph for the rollup — and its existing "with timings"
  is true for the first time, since a per-call duration is measured now rather than a row stamp.

- **The menu bar's gateway line is caption-sized.** It inherited body text and was the largest line
  in the panel, bigger than the Servers header it sits above; it matches the sidebar and
  Settings ▸ General now.

- **Settings reads General, Activity, What's New, Updates, About, Help**, and a pane's heading stays
  put while its cards scroll. The pane you last had open is remembered across the change.

### Internal

- Settings is built on swift-support-kit's `SettingsScaffold` and `AboutSettingsPane`, which took the
  package from 1.4.0 to 1.5.0.

- A Debug build never rewrites client configs on a profile change, and neither does a check script
  that spawns one: it keeps its own `profiles.json` but shares every config with the installed
  Release app, and `make builtin` once left `checkro-bastion` entries in the real `~/.claude.json`
  that way. `-autoWireClients YES` turns it back on, and a write that would change no bytes is
  refused before it takes a backup, since every rewrite is now an unattended one.

- `DemoSeed.version` is `1.18.0`, re-accepted across the six main-window plates.

- `ToolCost.short` gained a millions tier. The statistics pane is the first caller to sum a month of
  result bytes rather than weigh one listing, and "1014.4k" is a figure the reader has to convert.

- `CallStatsRollup` is dependency-free so `make unit` can compile it alone, which is the argument
  `ToolCost` already makes: a percentile read out of a histogram is arithmetic nobody can eyeball,
  and a retention rule that drops the wrong day is invisible until somebody opens the pane in
  November. Fifty-seven checks, including that the merge is commutative — the whole lock design
  rests on it — and that ninety days of a busy machine encodes under the stated ceiling.

- `ContextBill` holds the forecast arithmetic that lived inside `ClientDetail.contextBill`, so the
  client pane's sentence and the statistics pane's ranking cannot disagree about what a listing
  costs.

- `DemoSeed` seeds `ToolCostStore`, which blanked itself under a capture — so no plate in the app
  had ever shown a cost badge or a measured facade sentence. The window is 32pt taller for the new
  sidebar row, and every golden was re-accepted.

## [1.17.1] - 2026-09-11

### Fixed

- **The menu bar panel came up empty in 1.17.0.** Moving the panel's chrome onto swift-support-kit's
  shared `MenuBarPanel` took the package at 1.2.0, whose panel laid its middle band out at no
  height — so it drew a header and a footer with nothing between them, and the gateway line and the
  servers section were rendered below the panel's own bottom edge. Everything the menu bar exists to
  show was off-panel; the release that introduced the shared chrome is the release that shipped it
  bodyless. The requirement is 1.2.1 or newer now.

### Changed

- **The menu bar header pins the version to its trailing edge.** The name stays at the leading edge
  and the version goes hard right, which is the arrangement the fleet settled on. Bastion's own
  suffix placement was one of the two inputs to that decision and lost it.

### Internal

- `LicencePane`, `LicenceLinks` and `LicenceBanner` are `LicensePane`, `LicenseLinks` and
  `LicenseBanner`, matching `LicenseStore`'s spelling. Code identifiers only — the user-facing copy
  ("Licence key", Settings ▸ Licence) is untouched, and so is the `licence` value that
  `SettingsPane` persists under `settingsPane`, so nobody's selected pane moves on upgrade.

- `Changelog.markSeen()` records `CFBundleShortVersionString` directly instead of `AppInfo.version`,
  which returns `DemoSeed.version` under a capture — and `DemoSeed`'s own header forbids writing
  anything to the user's real preference domain. Both callers already guard against it, so nothing
  writes a demo version today; that is the reason to fix it now rather than after the one line that
  makes it a real write lands somewhere nobody reads as capture-sensitive.

- `SettingsPane.defaultsKey` records that a future move onto swift-support-kit's `SettingsSelection`
  must pass `legacyKeys: ["settingsPane"]`. Without it every user's selected pane silently resets to
  the first one, on the upgrade that ships the adoption.

## [1.17.0] - 2026-09-11

### Added

- **Help ▸ Report an Issue, Send Feedback and Bastion Support.** The Help menu opens the issue
  tracker, a feedback form on the website and a new support page, from the same shared package the
  other mgcrea apps use. The app still sends nothing: each item hands your browser a URL, and the
  app version, macOS version, Mac model and language it carries are in the address bar and editable
  on the form before anything goes anywhere. The tracker stays the primary channel; the form is for
  reports that quote your own servers, profiles or activity log.

### Changed

- **The app icon's fort sits behind the ridge instead of on top of it.** Standing in front of both
  hills at 580 wide, the fort's 90% ink laid a pale translucent band across the ridge wherever the
  two crossed, and at 16px the two shapes merged into one. The fort is 24/29 of that size now and
  takes the ridge itself as its base — the same curve, re-expressed between its two feet — so fort
  and hill share one edge and never overlap. The `.icon` bundle, the lockup and every website
  favicon, touch icon and card are regenerated from the new mark. The menu bar glyphs are
  deliberately untouched: they still draw the fort standing on the ridge, recorded in
  `design/README.md` as a known divergence rather than quietly changed.

### Fixed

- **A gateway that had died went on showing green.** `Gateway` keeps its state behind a lock and is
  `Sendable`, with nothing for SwiftUI to subscribe to, so `Gateway.shared.port` read inside a view
  body was a value sampled once and never revisited. The menu bar panel got away with it because
  `MenuBarExtra` rebuilds its content every time it opens; the main window has no such rebuild, so
  the sidebar's status row could sit on "Serving on 127.0.0.1:…" indefinitely — the one line whose
  whole job is to beat a client's "connection refused" to you. Both read an observable projection
  now, published by `Gateway.start()` on the failure path as well as the success one.

- **The menu bar panel had a phantom gap above the gateway line when licensed.** The licensed case
  returned an empty view from inside a `TimelineView`, which measures zero but remains a laid-out
  child, so the stack allocated spacing on both sides of nothing and the header sat 24pt above the
  line instead of 12. It also ran a fifteen-second timer for the lifetime of every panel open with
  no countdown to show for it. The licensed case contributes no view at all now, and only the trial
  and refused states build the timer.

- **The menu bar's trial banner offered a licence the rest of the app would not sell.** Its buy
  button was not gated on `isSelling`, which the Settings licence pane has always gated its
  identical button on — so a build made while the store is closed answered the same question two
  ways depending on where you asked it.

### Internal

- The website's CI job runs `feedback:check`, which fails the build when the form's CSP origin,
  field names or editable diagnostics drift — every one of which otherwise breaks in the browser
  with nothing in the build log.

- The menu bar panel's chrome — header, footer row, width and body scroll cap — comes from
  swift-support-kit's `MenuBarPanel` and `MenuBarFooter`, shared with the other menu bar apps in the
  fleet, instead of being written out here; two of the comments justifying the hand-rolled version
  had drifted far enough to disagree with each other about the panel's own width. What stays local
  is which rows the body draws and where the two glyphs go. The package requirement moved to 1.2.0
  with it: the adoption added the product while leaving the range ending at 1.1.0, the one tag
  carrying neither `SupportKitMenuBar` nor `SupportKitSettings` — which fails the build on a missing
  product rather than on a version, since a product Xcode cannot find is indistinguishable from one
  that was never written.

- `make deploy`, `make api-deploy` and `make site-deploy` match the manual command to every other
  repo under `~/Projects/apps`, and CI's two deploy jobs call them instead of an inline pnpm line
  plus a separate curl step — so the health probe and the deploy command live in one place and the
  hand path and the CI path cannot drift apart.

- The screenshot goldens and the website's images are re-taken, and `DemoSeed.version` moves from
  `1.14.0` to `1.17.0`. It had been deferred at both 1.15.0 and 1.16.0 and was three minors behind
  the app it was captioning in five plates.

## [1.16.0] - 2026-09-08

### Added

- **A reply can be stopped, and the chat says which tool it is waiting on.** The Send button becomes
  Stop while an answer is arriving rather than a second control appearing beside it, so the thing
  you reach for does not move. Stopping drops that question from what the model remembers — said in
  the transcript rather than left to be inferred — and rebuilds the session from the last complete
  answer, so an abandoned half-turn cannot sit in the context poisoning everything after it.

  Beside the spinner is the name of the tool currently in flight. A call is allowed three minutes
  before Bastion gives up on it, and a bare spinner for three minutes is indistinguishable from a
  hang. One question is also capped at six tool calls now: every call's output can be 2000
  characters, so a handful is the rest of the window, and a model looping on a failing tool could
  otherwise spend six timeouts before anybody could type again.

- **One press asks about every installed server, and the sidebar says which ones answered.**
  Whether a server had a newer version was a fact you could only collect one server at a time:
  open its pane, press the button, read the badge, go back, repeat. The Servers header carries a
  check-all control now, rows npm would move get an orange dot beside whatever else they were
  already saying, and Settings ▸ Updates has grown a Servers section listing every npm-installed
  server with its state — with Update All behind a confirmation that counts the running processes
  it is about to stop.

  Still not a timer. Nothing checks on launch, on a window appearing, or on a schedule; an answer
  is as fresh as the last press and is forgotten when Bastion quits rather than shown stale. What
  changed is that one press now covers nine servers instead of one.

  The Sparkle pane's caption was corrected on the way: it claimed the appcast was "the only network
  connection Bastion makes", which was never quite what was meant and stopped being defensible with
  an npm check sitting under it. It says "the only connection Bastion opens on its own" now, which
  is the claim `UpdateController` and `ServerInstaller` have both always actually made.

### Fixed

- **Leaving the chat pane threw the conversation away.** The pane was one arm of the window's
  `switch`, so a trip to the Log and back destroyed it — the transcript, the tools it was started
  with, the live session, and a reply that was still arriving with nobody left to receive it. The
  conversation is owned by the window now rather than by the view, so it survives navigating away,
  closing the window, and reopening it.

- **The transcript scrolled to the wrong place, or not at all.** It followed the last message's
  text, which a tool call is not — so a call arriving mid-answer grew the transcript under the fold
  and moved nothing. It also fought anyone scrolling up to re-read, dragging them back on every
  token. It follows the tail until you scroll away, stops, and offers **Jump to latest** while a
  reply is still arriving; asking something new starts following again.

- **Shift-Return did nothing in the composer.** Return was bound twice — once by the text field and
  once as the Send button's key equivalent — and removing the duplicate was not enough on its own:
  Shift-Return was then swallowed outright, no newline and no send, so the field never had the
  multiline behaviour its own line limit advertised. It inserts a newline now, and plain Return
  still sends.

  The tool picker is also disabled while a reply is arriving, with a note saying why. Changing the
  selection rebuilds the session, which would have discarded the answer being written into it.

- **A streamed token re-rendered the whole pane.** Every token re-ran the profile picker's pass over
  every server crossed with every profile, plus the budget arithmetic and the banners, because one
  view body read the messages. The header, transcript and composer are three views now, and only the
  transcript reads them.

- **Claude Desktop was being fronted with the facade it never needed.** "Load tools on demand"
  replaces a server's listing with a search tool and a dispatcher, and it is skipped for clients
  that already fetch a schema only when something reaches for it — a list that had one entry,
  Claude Code, because Claude Code documents the mechanism. Claude Desktop sat outside it on the
  grounds that no equivalent was documented for it, and `docs/clients.md` and the client pane both
  went further and stated as fact that Desktop takes the whole listing on connect. Nobody had
  checked.

  It was checked on 2026-09-08, and it defers. A one-tool server was wired into
  `claude_desktop_config.json` beside the usual surface, carrying two freshly generated tokens: one
  in the tool's description, one as the only allowed value of its required argument. Asked to quote
  either from context, Desktop 1.46388.4 produced neither, named the tool under a deferred listing,
  and then called it with the correct passphrase — a value nothing but the schema carried, fetched
  on the already-open connection with no second `tools/list`. Chat and Cowork behaved the same way.

  So the facade was costing these users rather than saving them anything: Desktop never held the
  schemas it buys back, and being fronted took its own tool search away, leaving three generic
  entries indexed where eighty-five specific ones used to be. `claude-desktop` joins the list, the
  website's figures say which clients they do not describe, and the flat claims in the docs and the
  pane are gone.

- **The per-client escape hatch was withheld from the clients that needed it.** The Context pane
  offered "set this to No" only for clients Bastion already believed defer. The reverse case — a
  client that starts deferring before Bastion learns it has — is the one nobody can report, and it
  is exactly what just happened. Both directions are offered now, and the pane says what Bastion has
  watched rather than asserting what a client does.

### Internal

- **The screenshot goldens had stopped describing the app, and the gate could not have said so.**
  The captures and the website's images were re-taken for the sidebar's new check-all control and
  update dot, but the goldens were left at the previous run. The difference is 318 pixels — 0.0085%,
  where the gate fails at 0.100% — so it would have passed forever while comparing the app against a
  baseline missing the release's headline feature. The goldens are accepted. `DemoSeed.version`
  stays at `1.14.0` deliberately: it renders in five plates, and moving it at this hour would sample
  a different desktop than the goldens were taken against for no gain.

## [1.15.0] - 2026-09-08

### Changed

- **X signs you in itself now, rather than asking for a client ID nothing read.** The `x` server's
  OAuth2 profile presented an `X_CLIENT_ID` field, and mcp-x has never read that variable — it holds
  its own token through child OAuth, like the other servers that sign in for themselves. The profile
  is **Sign in with X** now, wired to `x_login`, `x_get_auth_status` and `x_logout`, with no
  environment of its own. Anyone who filled that field in was configuring nothing; the sign-in
  button is what actually grants access.

- **The EULA names Magenta Creations.** It was the last surface still naming an individual, where
  the website's legal pages and the footer name the company throughout. It moves in two steps,
  which is worth stating rather than discovering: the site imports this file at build time, so the
  terms page changed on its next deploy, while the app carries its own copy and only agrees again
  with this release. It is also the document Stripe Checkout links as the terms consented to at
  purchase.

### Fixed

- **The What's New pane broke sentences that run on past the bold part.** Most entries here open
  with a complete bolded sentence, which reads well pulled onto its own line — but some bold only
  the subject and continue straight into the clause that explains it. The pane treated every lead as
  a standalone headline, so it put a line break before the comma and stranded the explanation. It
  tests for sentence-final punctuation to tell the two shapes apart now, and reassembles a flowing
  lead into a single markdown string, so emphasis and code spans still parse across the join.

### Internal

- **The website had no analytics at all, so its absence from every traffic report was a coverage
  gap rather than a zero.** Cloudflare Web Analytics is installed now, registered with
  `auto_install` false so it does not pool into the rest of the `mgcrea.io` zone, and embedded
  `is:inline` so Astro does not bundle it away from Cloudflare's origin. Both content security
  policy directives had to be opened, not only the obvious one: `script-src` to fetch
  `beacon.min.js`, and `connect-src` to let it POST, which is the half that fails silently with the
  tag sitting in the page looking perfect.

  The privacy page needed rewriting rather than a paragraph appended. It claimed the site ran no
  analytics script, and that the policy was `'self'` throughout so a third-party request "would be
  refused by the browser" — two sentences that would have become false on deploy. The app-level
  claim is the stronger one and stays, scoped explicitly to the app now: Bastion itself still sends
  nothing.

- **A keyboard user had no way past the sticky nav.** Every page is one long scroll and none of them
  offered a skip link. The `<main>` elements carry `tabindex="-1"` alongside the id, without which
  Safari and Chrome scroll the page but leave focus where it was — the link appears to work while
  doing nothing for a screen reader. The feedback email field had no `autocomplete` attribute
  either; the only one on the form was on the honeypot.

## [1.14.0] - 2026-09-07

### Added

- **A profile's tools, prompts and resources, in one place.** Every profile row has a `Tools…`
  button beside `Test`, and it opens the listing the app could not previously show: all three
  surfaces, read from the running server through that profile's own write gate, with a count on
  each tab, a filter, a per-tool token cost and the input schema behind a disclosure. Nothing in
  Bastion had ever asked a server for `prompts/list` or `resources/list`. The check sheet reads
  one page of tools and reports the five heaviest, on purpose; the Chat pane's picker is a budget
  control that drops everything the write gate touches. Neither answers "what is in here", and a
  static table in `servers.json` cannot: a Bastion listing is per profile and per client, which
  is the same reason `Dialect.listCacheScope` is `private`.

  It says which of the possible listings it is showing, because a number here can honestly
  disagree with one elsewhere in the app. Whether the gate was on or off; which tools Bastion
  removed, named and struck through, for a remote server whose catalog entry marks them as
  writes — a child server switches its own off at startup and cannot be asked what they were;
  and whether loading on demand means a client is sent three declarations in place of this list.
  Walking every page also hands `ToolCostStore` a better measurement than the check's, which
  stops at page one. `Bastion --capabilities=<profile>/<server>` prints the same three lists from
  a Debug build.

- **What changed, readable after you have already updated.** Release notes existed in exactly one
  place a user could reach: the sheet Sparkle puts up while it asks permission to install. That
  sheet is gone the moment you press Install, which left the one person most likely to want them
  — somebody who has just updated — with nowhere to look but `CHANGELOG.md` on GitHub. Settings
  has a **What's New** pane now, between About and Updates, because the three answer three parts
  of one question in that order: which build is this, what did it change, is there a newer one.

  It is generated, not bundled. `make changelog` compiles the last five releases of
  `CHANGELOG.md` into `Changelog.swift` the same way `make servers` compiles `servers.json` into
  `ServerCatalog.swift`, and `changelog-check` fails CI if the two drift — so the notes in the app
  are the notes in the repository, or the build goes red. `### Internal` sections are dropped at
  generation time rather than hidden at render time, so repo-facing prose about CI never reaches
  the binary at all. `[Unreleased]` is emitted separately and shown only in a Debug build, where
  it is true of what is running.

  The parse behind it is now shared with `changelog-notes.mjs`, which renders the appcast Sparkle
  reads, so the two cannot disagree about what a bullet is. Extracting it turned up a latent bug
  in the renderer's own placeholder scheme, and the tests in `scripts/lib/changelog.test.mjs` are
  written against the awkward shapes this file actually contains rather than tidy examples: a
  bullet with no bold headline, a headline with a code span inside it, and prose sitting between
  a `###` heading and its first bullet.

  Anything that shipped since the version you last read is marked, and says so from the menu bar
  panel and the main window's footer as well as in Settings — once, until you look. A fresh
  install is treated as caught up rather than greeted with five unread releases.

### Fixed

- **A server that shells out to `npm` could not find it.** Children are spawned with a
  deliberately minimal `PATH`, which was `/usr/bin:/bin` — so `mcp-npm`'s publish tool, whose
  `npm pack` runs the package's own prepare script, died several layers down with
  `sh: npm: command not found`. Neither `Resources` nor `Resources/npm/bin` fixes it: the first
  holds an `npm` that is a directory, and the shims in the second locate npm relative to node's
  prefix (`<prefix>/bin/node` plus `<prefix>/lib/node_modules/npm`), which the flat bundle layout
  is not, so they fail with "Could not determine Node.js install directory". `make node` now
  stages a `Resources/bin` of symlinks to the `-cli.js` entrypoints, which skips prefix detection
  entirely, and every child gets that directory in front of `/usr/bin:/bin`. What is added is
  exactly node, npm and npx from this bundle — never the developer's shell PATH, and nothing a
  profile can point elsewhere.

  `scripts/verify-servers.sh` now asserts it before signing, with `env -i` so an inherited PATH
  cannot pass the check on the developer's own npm. Every existing step ran the two binaries by
  absolute path, which is how a bundle that no child could shell out from passed all of them.

### Changed

- **The npm catalog entry documents the variables it always read.** `NPM_BIN`, `NPM_TOTP_LABEL`,
  `NPM_TOTP_SECRET` and `NPM_TOTP_KEYCHAIN_SERVICE` are now in the profile editor, and
  `NPM_OTP_MODE` lists `totp` — the only mode that answers npm's second factor without a human,
  and therefore the only one an unattended publish or trusted-publisher batch can use. It was
  missing from the description, which made the mode undiscoverable from Bastion.

## [1.13.0] - 2026-09-07

### Added

- **A shield in front of the provenance badge, and a seventeenth package behind it.** The badge
  1.12.0 introduced now carries `checkmark.shield.fill` at its own teal tint, both in a server's
  pane and in the catalog row. `Badge` gained an optional glyph to do it, defaulted to nothing, so
  every other call site renders exactly as it did.

  `@mgcrea/mcp-x` published 0.3.0 from GitHub Actions in the meantime, and its attestation names
  the repository the entry already links, so seventeen of the twenty-three npm entries carry the
  badge rather than sixteen. Checked against the registry rather than assumed, which is the only
  way the claim is worth anything.

### Fixed

This release is mostly a hardening pass over the gateway, the supervisor and the purchase path. Several of the entries below are reachable by anything that can open a connection to the port, so they are worth reading before deciding to defer the update.

- **One crafted request could take the whole app down, before it was ever asked who was sending
  it.** `Int("-1")` parses. The fill loop was then skipped, `body.count >= declared` passed, and
  `body.prefix(-1)` hit `Collection.prefix`'s own precondition — which kills the process, not the
  connection. It ran on the connection thread BEFORE the Host, Origin and bearer-token checks, so
  it needed nothing but the ability to reach the port: every client session and every supervised
  child went down with it. Reproduced with a single request against a running build. The gateway
  now answers 400 and keeps serving.

- **A progress frame could be written into a different client's response.** A frame is looked up
  under the supervisor's lock and delivered outside it, from the child's reader thread. If the
  reaper expired the waiter and resumed the connection thread in that window, the connection's own
  `defer` could `close(2)` the socket before the reader's write landed — and a free descriptor
  number is one the kernel is entitled to hand to the next accepted connection. The write then
  landed in somebody else's response.

  `HTTPStream` now tracks a closed flag under its own lock, set by that `defer` before the close
  runs and checked by every write. A frame is either written in full to a descriptor that is still
  ours, or not written at all.

- **A double-spawn race could leave an orphaned server holding a profile's credentials.**
  `ensureRunning()` was check-then-act, so two connection threads that both found a dead child
  could both start one; nothing ever terminated the loser. Worse, the orphan's eventual exit tore
  down the child that had won, because `childExited` cleared the pending state unconditionally.

  A semaphore now serialises start-and-handshake, and `childExited` is a no-op unless the exiting
  process is the instance's current one. The idle-sweep timer moves under the same lock, since
  `stop()` is reached from three threads and every other field there was already guarded.

- **Four gaps in the remote-server OAuth flow.** `PKCE.init` and `randomState` discarded
  `SecRandomCopyBytes`' status, so a CSPRNG failure produced an all-zero verifier or state in
  silence — a predictable challenge and a predictable CSRF token. That is now fatal, matching
  `GatewayToken.mint`. The callback checked `error` before `state`, so anything that could reach
  the ephemeral loopback port could abort an authorization in flight and have it read as the
  provider's refusal; state is checked first now. `resourceMetadataURL` split a 401 challenge on
  every comma, truncating a quoted `resource_metadata` value containing one, and is now a
  quote-aware scan. And the callback's accept loop polled with a deadline while the one-byte `recv`
  after `accept` had none, so a browser's speculative pre-connect that sent nothing parked the
  authorization until the app restarted. Each fix ships with a `scripts/remote-check.swift` case
  that fails without it.

- **The SSE parser would buffer without limit, and rescanned from the start on every chunk.** Every
  other reader in the app bounds what it will take from an untrusted source; this one, fed straight
  from `URLSession` by a remote server, did not — and its rescan made a long stream quadratic. Both
  are now handled the way `Supervisor.readLoop` already handled its own: a 32MB ceiling, and a scan
  that resumes two bytes before the last cut.

- **A client config backup kept the previous bearer token at the original file's permissions.** The
  backup written ahead of a rewrite inherited the source's mode, so re-wiring a world-readable
  config left a sibling `.bastion-backup` holding the OLD token, readable by anyone, indefinitely.
  It is now `chmod`'ed 0600 like the file it backs up.

- **An install could hang forever, and the row could never be retried.** Both the install and the
  update-check subprocess read to EOF with no deadline, so a registry that accepted the connection
  and then said nothing parked the call indefinitely. Because `running[server.id]` is cleared only
  when the task returns, every retry was refused for the life of the app while the row sat on
  "Installing…" with no way to dismiss it. A watchdog now SIGTERMs after five minutes and the call
  surfaces a named timeout.

- **A locked keychain told every client to re-wire itself.** `identify(_:)` ran on every request
  ahead of everything else, doing a `SecItemCopyMatching` over the whole account namespace plus a
  decrypting read per issued client. That set changes only when a client is wired or unwired, so it
  is cached for 60 seconds now and invalidated explicitly on issue and revoke.

  The cache also separates two states the old `Optional` collapsed into one: a token Bastion does
  not know (the client's problem, still 401) and a keychain that will not answer at all (this
  app's problem, and usually transient). The second answers 503 now, instead of sending the owner
  of a locked keychain off to re-wire every client they have.

- **A revoked licence could be mailed out again, and a dispute could restore the wrong one.**
  Five gaps in the purchase webhook, with the schema to support them. `fulfil` re-sent a revoked
  licence's key on any redelivery past the cooldown — or on a dashboard "Resend" — under a note
  promising a refund that had already been paid. `charge.dispute.closed` with status `won` restored
  ANY revoked licence for that payment intent, including one revoked by an unrelated refund; it is
  scoped to `revoked_reason = 'disputed'` now. The only idempotency key was `stripe_session_id`,
  which stops a second licence but not a second email, so every webhook event id is recorded once
  handled and a duplicate delivery is a no-op. `checkout.session.async_payment_succeeded` and its
  failed twin were unhandled, so a delayed-notification method — SEPA and its relatives — could
  charge a customer and mint nothing; both route to the same path. And `/thanks` served a licence
  key with no cache-control, while the 404 page hardcoded the site's host instead of reading the
  `SITE_URL` binding that was declared and never read.

### Internal

- **CI gates two checks that had only ever run by hand.** `generate-revocations.mjs` claimed in its
  own header that CI checked the committed list was current; nothing did, so a refund with no
  follow-up `make revocations` shipped a stale list with no signal anywhere. That drift check runs
  in the Manifest job now. `make license-check` runs in the App job, compiling the real
  `License.swift` and verifying a Node-minted key against it — the drift between the two signing
  implementations is invisible to either side's own tests. It skips on a fork with a warning, since
  it needs the signing key.

  Both deploy jobs' "no token, skipping" branch now emits a `::warning::` annotation rather than a
  plain echo. A rotated `CLOUDFLARE_API_TOKEN` previously left a green Deploy step on every push
  while production stayed frozen, with nothing anywhere surfacing it.

- **`catalog-check` went blind on an entry and reported the opposite.** Every check assumed a
  literal `env.NAME` or `process.env["NAME"]` read, so when `mcp-x` moved its config to a
  `bool(name)` helper closing over `env[name]`, the detector lost the entry and reported seven
  problems — including "writeGate `X_ALLOW_WRITES` is not read by mcp-x", when the gate had been
  fine the whole time. A helper is recognised only once its own body has been seen indexing `env`
  with its own parameter, which keeps the assertion as strong as the literal case: not "trust any
  one-argument function", but proof that `bool("X")` really is a read of `X`. Helpers routing
  through `parseBool` are tracked separately so the write-gate boolean check still holds, and it is
  verified against two probes that must keep failing.

- **The catalog's counts are gated where they are written as words.** `docs/servers.md`,
  `SECURITY.md` and `llms.txt` each state the catalog's size in words, mid-sentence and outside the
  generated regions `servers-check` covers — which is exactly how they went stale after the iOS
  Simulator entry landed. Twelve claims are asserted against the real counts now: `--check` fails,
  a plain run warns, since a script cannot rewrite prose that reads as prose. The stale figures
  themselves are corrected, along with `README.md`'s description of `catalog-check`, which said it
  "skips, passing" without `MCP_ROOT` when `make catalog-check` runs `--strict` and fails.

- **The push script can no longer put test-mode Stripe credentials on the production Worker.**
  `.test.vars.example` documented a rehearsal against a test-mode deployment, but `wrangler.jsonc`
  declared one Worker and the script passed no `--env`, so `wrangler secret bulk` always targeted
  production: following the documented steps replaced the live `STRIPE_WEBHOOK_SECRET` with a
  test-mode one and refused every real payment as an invalid signature. A test environment is
  declared now, with its own D1 binding, rate limiters and vars, and the script refuses test-mode
  credentials without an explicit `--env`. Five tests cover the refusal paths and none of them
  reach wrangler.

- **Build and script guards.** An interrupted `curl` left a truncated `SHASUMS256` that satisfied
  `[ -f ]` forever while the failure handler deleted only the tarball, so `make node` re-downloaded
  a good archive and failed identically on every later run; it deletes both now. `appcast` gained
  `sparkle` as a prerequisite, having worked in CI only by the accident that `build-release` runs
  `bundle` first. `notarize` checks all three required variables before spending a minute building
  a 60MB zip rather than only `AC_KEY_ID`. `facade`, `provenance` and `provenance-check` were
  missing from `.PHONY`. `mint-license.mjs --out` writes at 0600 like every other secret this repo
  emits, `migrate-mcp-json` names the fix instead of throwing a raw ENOENT at a missing `MCP_ROOT`,
  and `generate-revocations.mjs` escapes licence ids through the same `JSON.stringify` escaper the
  catalog generator uses, rather than interpolating them into Swift.

- **Documentation corrections.** `clients.md` now says what a per-client gateway token actually
  scopes: it identifies which client is asking and revoking it signs out that client, but it is not
  a permission boundary — any valid token reaches every profile and Bastion's own control plane,
  and the file it sits in is the real boundary. `licensing.md` documents the two idempotency keys,
  the scoped dispute restore, delayed-payment handling, and why `POST /license/resend` has no
  caller and is not getting one. `.env.example` drops a described-but-absent "skipped" branch for
  `make revocations` — silently doing nothing after a refund is the exact failure it exists to
  prevent — and documents five load-bearing knobs that had none: `BASTION_PORT`, `MCP_ROOT`,
  `PROFILE`/`SERVER` and `VERIFY_OFFLINE`/`VERIFY_PROBE`. The safety comment on `onMain` now names
  what breaks if the main thread ever waits on a connection thread.

- **Website and repository.** `/checked`'s top section was an `h2`, leaving that page's outline
  starting a level below every other; `terms.astro` hardcoded the source-licence and licensing-doc
  URLs that `config.ts` already exports, so a repository rename would have left two 404s on the
  page a buyer consents to at checkout. `apps/api/.wrangler/` — the local D1 that `migrate:local`
  and the Worker suite rebuild from `migrations/` — is ignored.

## [1.12.0] - 2026-09-06

### Added

- **The iOS Simulator joins the catalog.** Thirty-four entries now, twenty-three children and
  eleven remote. It drives a booted simulator — screenshots, the accessibility tree, taps, swipes,
  typing, app lifecycle and the staged environment — and installs from `@mgcrea/mcp-ios-simulator`.

  Two lanes reach it and they fail independently. `xcrun simctl` covers app lifecycle, the staged
  environment and the screen itself; only the accessibility tree and synthetic touches go through a
  WebDriverAgent runner, reached over the HOST's own loopback because a simulator shares the host
  network stack. That split is the real difference from the iOS Device server, where seeing
  anything at all requires the runner: here `simctl io screenshot` needs none, so everything except
  `ui_tree` works before one has ever started — and once writes are on, the server can start the
  runner itself. `ios_simulator_diagnostics` reports the two lanes separately.

  It takes no credentials, so it has no auth modes, and unlike the device server there is barely
  any setup either: a simulator needs no pairing and no Developer Mode toggle, so there is nothing
  for a profile to hold. `IOS_SIMULATOR_ALLOW_WRITES` gates the fourteen tools that actually drive
  it.

  The package itself defaults writes ON, the only entry here that does, reasoning that a phone
  belongs to a real person while a simulator is disposable and holds nobody's data. That default is
  never reached under Bastion, which writes the gate value explicitly on every spawn: the profile
  toggle is what decides, and a profile with writes off spawns a server that has not registered the
  driving tools at all.

- **Catalog entries say which packages npm can tie back to the repository they link to.** A
  `provenance` badge now sits beside the package name in a server's pane and in the catalog list,
  and the website marks the same entries. Sixteen of the twenty-three published packages carry a
  SLSA build attestation from GitHub Actions; the seven that do not are not suspect, they publish
  the older way, so the badge is only ever shown and never negated.

  The claim is deliberately narrower than "attested". A bare attestation says some CI somewhere
  built the tarball, which is a thing a typosquat of a popular package can have too. What is
  checked is that the workflow's repository matches the `docsUrl` the entry already advertises, so
  the badge means the bytes trace to the source the reader can go and look at. All sixteen match
  today, which makes the check a drift detector rather than a one-off audit.

  It is a smaller claim than a review, and it is placed to say so: under the paragraph in a
  third-party server's Package card that finishes explaining nobody here read the code. Provenance
  ties a package to a source; it does not vouch for what is in it.

  `make provenance` prints what the registry currently holds, and `make provenance-check` fails
  when a claim in `servers.json` no longer does. Neither runs in CI, and neither belongs to the
  generator: it has to stay offline and deterministic because `servers-check` is a drift
  gate, and somebody else publishing overnight must not turn an unrelated pull request red. The two
  directions of drift are not treated alike — a stale `true` is a hard failure, because Bastion
  must never claim provenance it cannot show to someone deciding whether to run code on their
  machine, while a stale `false` is only advice, because a third party improving their release
  process is good news and good news must not fail a build.

  `list_catalog` returns the flag too, so a model choosing between two servers that do the same job
  has one trust signal it can actually act on.

### Changed

- **A listing too small to be worth searching is no longer fronted, whatever the switch says.**
  Loading tools on demand now resolves a third term beside the server's switch and the client's
  own deferral, and this one is measured rather than configured: a listing is fronted only when it
  has at least twice as many tools as the facade would send in its place, and costs at least twice
  as many tokens. Both have to hold.

  The count is the term that decides the real cases, and it is not a proxy for the bytes. What
  this feature sells is not compression, it is selection — eighty-five schemas go unsent because
  an agent needed two of them. A server exposing three tools offers no selection to make, so the
  index costs two round trips to learn what one listing already said.

  That is most of the remote catalog's shape. Cloudflare's hosted endpoint exposes `search`,
  `execute` and `docs`; Stripe ships a read and a write dispatcher beside its own search. They are
  already this design, and their listings are not small in bytes — Cloudflare's three descriptions
  measure about 1.7k tokens — so a floor counting bytes alone would front them and buy nothing.
  Nor can Bastion recover what a vendor's dispatcher already took away: the real tool name
  upstream _is_ `execute`, so the audit row says `execute` either way, and the one advantage of
  doing this in the gateway does not apply.

  Measured rather than listed, deliberately. A set of vendors known to front their own tools would
  rot the first time one unpacked its dispatcher, and would do nothing for the small child server
  with the same problem and no vendor to name. Where the floor holds, the server's card says which
  half held instead of rendering a saving of nothing, the client's context bill counts the real
  listing, and `get_server` reports it as `lazy_tools_note`. It governs what is ADVERTISED only —
  a client still holding a fronted list goes on calling through it, which is the rule a pre-toggle
  tool name has always followed.

## [1.11.0] - 2026-09-06

### Added

- **The writes get their own dispatcher, so an editor's approval rule stops collapsing.** The
  facade's one real cost was that every call reached the client as `bastion_call_tool`, so a rule
  covering `app_store_connect_list_builds` ended up covering `..._update_app` too. A profile whose
  server Bastion can classify is now served a fourth tool, `bastion_call_write_tool`, and the
  ordinary dispatcher REFUSES anything Bastion knows to mutate — naming the other one, so the next
  call succeeds. Allowlisting `bastion_call_tool` in an editor can no longer run a write, and that
  is a property Bastion holds up rather than a hint it asserts and hopes the host respects. The
  two are disjoint in both directions, so nothing downstream has to check the split twice.

  `bastion_call_tool` still carries no `readOnlyHint`, and that is deliberate. A tool in neither
  the manifest's `writeTools` nor the server's own annotations is UNCLASSIFIED, and the house rule
  is that silence is not a no. Bastion already bets that way for its own gating, but that bet only
  decides Bastion's refusal; putting it in an annotation moves it into the editor's confirmation
  prompt, where being wrong means a mutation nobody was asked about. Refusing the writes it knows
  is honest and checkable. Claiming to be read-only would be neither.

  Classification comes from the manifest's `writeTools` ORed with what the server annotates, so a
  server that says nothing either way keeps exactly the three tools it had rather than gaining a
  fourth that would be a guess — and a profile with writes off has nothing to dispatch to, so it
  keeps three as well. Seven catalog entries declare `writeTools` today; Bastion's own server
  annotates every tool it exposes.

- **Every client now says what it is actually being sent.** Each server pane already quoted its
  own figure and each one looks survivable alone; a client wired to five of them pays the sum on
  every connect, and nothing in the app added them up. The Clients pane does now, under Context,
  and it resolves both axes into the one number that matters: a server loading on demand counts as
  its three or four declarations rather than its full listing, and a client that defers schemas is
  told it is sent everything but holds only the names — no alarm, and no false comfort either.

  It says "measured", and names how many of the wired profiles have a figure, because
  `tool-costs.json` holds one only for a profile something has actually listed. The total is a
  floor, and a floor that says so.

### Changed

- **"Load tools on demand" moved from the profile to the server.** It was stored per profile,
  with the control on a server writing through to every one of its rows — which is why that
  control needed a "Mixed" position at all. Mixed was never a state anybody set out to reach; it
  was the shape of the storage showing through the window.

  The question the switch answers is _is this listing big enough to be worth the trade_, and a
  listing is a property of the server: `appstore-connect` is 85 tools, `reddit` is 14, and two
  profiles of one server differ in credentials and in the write gate rather than in whether
  eighty-five is a lot. The one disagreement that genuinely was per profile — "this one feeds
  Claude Code, which defers by itself" — is the client axis above, where a profile feeding two
  clients can be answered honestly instead of averaged.

  A `lazyTools` already written on a profile is carried onto its server once, on the first launch
  after upgrading, and the key then leaves `profiles.json` on the next save. `upsert_profile`
  still accepts `lazy_tools` and now writes it through to the server: an argument that starts
  being silently ignored is worse than one that was renamed, and the schema says out loud that it
  moves every profile of that server. `list_servers` and `get_server` report it, which is where it
  lives now.

### Fixed

- **The cost figure stopped rounding in its own favour.** A measurement now records how many of
  its tools Bastion could tell were writes, so a view can distinguish "no writes here" from
  "Bastion cannot tell". Without it `ServerDetail` had no way to see a server that classifies by
  annotation alone — the manifest is all a view has — and understated the facade by the fourth
  declaration on every one of them. The same figure drives a new caveat: where load-on-demand is
  on and Bastion could classify nothing, the pane says so, because that is the case where one
  approval rule in the editor still covers every call including the writes.

### Internal

- **`make facade` now covers the dispatcher split and the migration under it.** The gate asserted
  three tools and a single dispatcher, so both of this release's changes would have passed it
  without noticing them. It counts four where Bastion can classify the server, drives an
  `upsert_profile` through `bastion_call_write_tool` to exercise the write path end to end, and
  reads `servers.json` back to confirm a `lazyTools` left on a profile was carried onto its server
  row. That carry is the migration's only input and it runs once, so a check that skipped it would
  have had nothing to fail on the second launch.

- **The client guide describes the fourth tool and where the switch now lives.** `docs/clients.md`
  listed three facade tools and located "load tools on demand" on the profile, which is the
  bargain the previous release struck rather than this one. Both are rewritten, including why
  `bastion_call_tool` still carries no `readOnlyHint`.

## [1.10.0] - 2026-09-06

### Changed

- **A client that already defers tool schemas is never fronted.** "Load tools on demand" was a
  decision about a profile alone, and a profile feeds every client wired to it at once. Claude
  Code has loaded MCP schemas on demand by itself since 2.1.191, so turning the facade on for a
  profile it reads spends the whole cost and buys back only the tool _names_ — and it does worse
  than nothing besides: the host's own tool search then indexes Bastion's three generic entries
  instead of the server's eighty-five, so `app_store_connect_list_builds` stops being reachable by
  keyword at the client layer even though `bastion_search_tools` still is. The comment in
  `ToolFacade` has said so since 1.7.0 and nothing acted on it, which left `ServerDetail` quoting a
  67x saving to the one client it was not delivering to.

  The decision is now two switches and an `and`, not one: the profile answers _is this listing big
  enough to be worth the trade_, and the client answers _does this client need the help at all_.
  They are resolved independently and nobody fills in a grid — the gateway already knows which
  client is asking, because the bearer token identifies it, so the second term is a set lookup at
  the line that was already comparing that same string.

  Which clients defer is an allowlist backed by evidence rather than a capability field, and it has
  one entry. An unrecognised client does not defer: the client axis is an exception to something
  the user asked for, and an exception with no evidence behind it is not an exception. Being wrong
  in this direction shows up as a listing that shrank and is one click from fixed; being wrong in
  the other would make a switch somebody turned on quietly do nothing, with no symptom naming the
  cause.

  It is an allowlist rather than a fact because Bastion cannot see the thing that decides it —
  `ENABLE_TOOL_SEARCH=false`, a custom `ANTHROPIC_BASE_URL` or an older build all turn native
  deferral off, and the token only says which config file it was written into. So each client
  carries the same three positions the rest of the app uses, in the Clients pane, and the escape
  hatch has to live there rather than on the profile: overriding a profile to get Claude Code
  fronted again would drag Claude Desktop along with it.

### Internal

- **The website's context-cost section now names the client its figures do not describe.** The 67×
  cut and the token counts beside it are what a client that takes the whole listing pays, and the
  reader likeliest to arrive on that page is running the one client that is never fronted. A number
  promised to somebody it will never reach is worse than a number left out. The paragraph reads
  `CONTEXT.skips` rather than spelling the name out, so the page follows the allowlist when it
  grows instead of depending on somebody remembering this sentence exists, and the config names
  `ToolFacade.clientsDeferringSchemas` as the authority the way it already does for the default.

- **`make dialect` can no longer grade the wrong binary.** `dialect-check.sh` read `BASTION_PORT`
  for its readiness probe and passed it to the checks, but launched the app without
  `-gatewayPort`. So a non-default port could not work at all — nothing ever bound it — and at the
  default the build under test failed to bind against a Bastion running from `/Applications`,
  leaving every check to quietly run against **that** copy and report on its dialect instead. It
  now passes the flag the way `audit-listener.sh` always has, and asserts the listener on the port
  belongs to the pid it just started, refusing with the fix rather than producing a full page of
  passes about someone else's build.

## [1.9.0] - 2026-09-05

### Added

- **Progress on a long call, streamed to the client that asked for it.** A POST to
  `/s/<profile>/<server>` can now be answered with `text/event-stream` carrying the child's
  `notifications/progress` ahead of the result, instead of going silent until the whole thing
  finishes. This is the current transport rather than the deprecated one: still one POST and one
  response, no `Mcp-Session-Id`, no replay, and `GET`/`DELETE` are still 405.

  It is opted into twice — the request must carry a `progressToken` **and** an
  `Accept: text/event-stream`. Every conforming client already sends that header unconditionally,
  so gating on it alone would have changed the shape of every response in the product overnight for
  no gain on the calls that emit nothing. The token requirement is also what keeps the status codes
  intact: an unknown method carries no token, so it never streams and is still a 404 with `-32601`.
  The stream head is written on the first frame, so a call that emits no progress is answered
  byte-for-byte as it was before.

  The token is remapped on the way out, for the same reason ids already were. One pipe carries
  every client of a child and two clients are free to have picked token `1`; the token Bastion
  sends upstream is the internal request id, so `pending` is the token table too and there is no
  second numbering to keep in step. The client's own token, and its type, come back unchanged.

  `bastion-bridge` reads the stream as well, writing each frame to stdout as its own line — so
  Claude Desktop, the one client that cannot be handed a URL, is not left out.

  Still gaps, and now for a sharper reason: `list_changed` and `subscriptions/listen` name no
  request, so a per-request channel cannot carry them. Remote servers still collapse their stream,
  because `RemoteEndpoint.verify` refuses a rebinding answer only while the body is buffered.

- **A search field on the catalog tab.** Thirty-three entries had no way in but scrolling. It
  filters over the id, the display name, the summary, the npm package and the endpoint, because the
  title is the one field somebody searching may not know: `sentry` finds the entry by name,
  `issues` finds it by what it does, and `@sentry/mcp-server` finds it when a package name is what
  was pasted in. Pinned above the list rather than scrolling with it, and the text survives a trip
  to the Custom tab and back — switching tabs to check a package name is not a reason to retype it.

### Internal

- **The three places that said Bastion never streams no longer say it.** The README, the website's
  gap list and this file all claimed a response is a single JSON object and never a stream, which
  the entry above makes false. What replaces it is narrower and still true: a POST carrying a
  `progressToken` and an SSE `Accept` is answered with a stream, and what remains missing is
  `list_changed` and `subscriptions/listen`, which name no request and so cannot travel a
  per-request channel. A remote server's stream is still collapsed, and that gap now carries its
  real reason — `RemoteEndpoint.verify` refuses a rebinding answer only while the body is buffered
  — rather than the routing one it used to share. The README's `make unit` count was 183 against an
  actual 467 before any of this, so both counts were re-derived rather than incremented.

- **`ServerSentEvents.swift` moved to a `Shared` group both targets list**, so the bridge reads a
  stream with the same parser the gateway writes one with, rather than a second copy of it. An
  explicit `PBXBuildFile` pointing into the app's own synchronized group is accepted by the project
  format and then silently ignored at build time, which presents as "cannot find ServerSentEvents
  in scope" with the reference plainly there in the file.

- **The website's Status section became Gaps.** Fourteen rows all tagged _built_ by 1.0.0 was a
  build-order table standing next to four sections that already make the same claims with a demo
  attached, and the nav had dropped it. Only the half with no other home survives: what the app
  does not do yet. The anchor stays `#status`, because the footer and any external link already
  point at it.

- **Baseline security headers on every route.** `Strict-Transport-Security`,
  `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy` and `Permissions-Policy`, ahead of
  the per-path caching rules already in `_headers`.

- **Each app's `deploy` script is now `release`**, matching the vocabulary the rest of the repo
  uses, and `ci.yml`'s two deploy jobs follow. The old name also collided with pnpm's own built-in
  `deploy` command, so a hand-deploy needed `pnpm ... run deploy` to avoid
  `ERR_PNPM_INVALID_DEPLOY_TARGET`; `pnpm --filter @mgcrea/bastion-website run release` has no such
  twin.

- Toolchain bumps: oxfmt 0.62.0 → 0.66.0, oxlint 1.77.0 → 1.81.0, and the Astro half — astro,
  tailwindcss, wrangler, sharp and the `@astrojs/*` packages — to their latest patch and minor,
  with `wrangler.jsonc`'s `compatibility_date` alongside.

## [1.8.0] - 2026-09-05

### Added

- **Load tools on demand, app-wide and per server.** 1.7.0 kept the answer on the profile, which
  is where it belongs and not where anybody makes it: a saving reachable only by editing profiles
  one at a time is a saving nobody finds. Two more places to set it, and neither stores a second
  answer of its own.

  Settings › General now carries the default every profile follows. `Profile.lazyTools` goes
  tri-state — no value means "follow the app-wide switch" — so a profile that has disagreed keeps
  its override through an unrelated edit, instead of having the current default frozen into it by
  the next save.

  The server pane carries the tier between the two, under the profile rows it applies to, because
  the decision is almost always about one server: `appstore-connect` is 85 tools and 26.2k tokens,
  `reddit` is 14 and 3.3k, and nobody wants the same answer for both. It writes through to every
  profile of that server rather than storing a third answer — the absent value included, so
  **Default** there still means "follow the app-wide switch" rather than freezing today's answer
  into four rows. Profiles that already disagree read **Mixed**, which is a state somebody arrived
  at from the profile editor and not one to round off; a control that quietly read "Off" there
  would hide the profile that is on. Its caption quotes the measurement one of those profiles
  actually took, so the saving on offer is this server's own rather than the one from the
  changelog.

  Still off by default, and Settings names the client it is wrong for. That matters more than it
  did per profile, because the switch now moves every profile at once and Claude Code is the
  client most people are running — it defers tool schemas by itself, so a profile wired to it
  gains nothing here and still pays the coarser approval rule.

### Fixed

- **`bastion_search_tools` no longer answers "no tool matches" when one does.** A model searching
  `prod/appstore-connect` for `version builds submission` was told nothing matched, out of 85
  tools, because the one that does says "its build and metadata" and the query said "builds".
  Three things were wrong with the matching and all three are fixed: a plural now folds onto the
  singular a description happens to use; a word no tool carries no longer empties the result, which
  instead falls back to the tools that matched the most of the query and says which word missed;
  and matching reads the whole description rather than the 160-character summary it prints, so
  `testflight build` finds `list_builds`, whose description mentions TestFlight only past the cut.
  The index was the only way in, so a query that came back empty sent the model to the full listing
  the feature exists to avoid sending.

### Internal

- **The site measures what a connect costs.** The 67× saving was reachable only from this file. A
  section between _How it works_ and _Audit_ now shows what `prod/appstore-connect` costs a client
  on connect, what the three tools cut it to and what that trades away, with one more line in the
  status list. Its figures sit in `config.ts` beside a note naming the files that are the
  authority, and the ratio is quoted from the unrounded totals rather than recomputed from the two
  rounded figures printed next to it — a reader who does that division and gets a third number
  stops believing both.

- **The hero shows the wiring as a diff.** It was two lines under the caption "no secret in it",
  asking a first-time reader to take on faith that a secret had ever been there. It now strikes out
  `mcp-shopify`'s real invocation and its environment variables and adds the gateway URL in their
  place, so the page shows what wiring removes instead of asserting it.

- **The facade checks cover the tri-state.** `make facade` sets the app-wide switch on and gives
  its three scratch profiles one state each — one following the default, one overriding to off, one
  overriding to on — so every assertion it makes about the facade is also an assertion that the
  app-wide default reaches a profile at all. A default nothing reads is a switch that silently does
  nothing, and it is the one failure the per-profile version could not have had. `make unit` gained
  the search cases behind the fix above.

## [1.7.0] - 2026-09-04

### Added

- **Load a profile's tools on demand.** A profile can now hand its clients three Bastion tools —
  `bastion_search_tools`, `bastion_describe_tool`, `bastion_call_tool` — instead of every tool its
  server exposes. `prod/appstore-connect` goes from 85 tool definitions and about 26.2k tokens on
  every connect to three and about 0.4k, a 67x cut, with the full searchable index costing 3.2k
  only if something asks for it. Off by default, per profile, in the profile editor under Context
  and on `upsert_profile` as `lazy_tools`.

  MCP has no method for fetching a tool's schema later. `inputSchema` is required in a `tools/list`
  entry and clients validate it, so a name-only listing is not a cheap server, it is an empty one.
  Replacing the tools with an index and a dispatcher is the only lazy discovery the protocol
  permits, and it is what `mcp-sentry` and `mcp-stripe` already ship as servers.

  Bastion doing it rather than a server has one advantage, and it is the reason this is worth
  having here: Bastion performs the dispatch, so it opens `bastion_call_tool` back up into the
  ordinary `tools/call` it stands for before anything else sees the frame. The audit chain, the
  Activity window, `CallCapture`'s secret-argument rules and the write gate all go on naming the
  real tool. A facade bought as a server cannot do that, and flattens a supervised gateway into a
  bag of anonymous calls.

  The cost is on the client's side and the toggle says so: every call reaches the editor as
  `bastion_call_tool`, so one approval rule there now covers every tool on that server. This is the
  first switch in the app that trades rather than tightens, which is also why it is per profile —
  a profile feeding Claude Code, which already defers tool schemas by itself, should leave it off
  and lose nothing; a profile feeding a client that cannot has no other way to stop paying.

  On all three transports, because a behaviour that appears on two and not the third is worse than
  one that appears on none. A child's catalog is fetched once and held for the process, following
  `nextCursor` to the end — under a facade a tool reachable only through the dispatcher is a tool
  that has silently ceased to exist if page two goes missing. The badge on the profile row carries
  both figures, "0.4k of 26.2k", rather than replacing the measurement with the saving.

### Internal

- **The facade has checks on both sides of the app.** `make facade` drives it end to end against a
  running Debug build — the saving, the way in, the audit, the gate — and `make unit` gained the
  routing half, which needs no app and no network. The end-to-end half is what asserts the claim
  that matters and cannot be made without a process: that `bastion_call_tool` is opened back into
  the real `tools/call` _before_ the audit chain and the write gate see it. A facade that only
  routed correctly in a unit test would still be able to launder every call through one name.

- **The site's buttons no longer flash blue on first paint.** Colour utilities are references, not
  literals — `color: var(--color-fg)`. The palette sat in a `:root` block appended after Tailwind's
  output, so the literals landed in the last ~13% of the bundle while the utilities reading them
  sat a third of the way in; a browser painting from a partially parsed stylesheet resolved every
  one to invalid-at-computed-value-time and fell back to the UA link blue. The tokens moved into
  `tokens.css` ahead of the utilities, and `public/_headers` now serves `/_astro/*` as `immutable`
  — those filenames carry a content hash, and Workers Assets had been putting a conditional request
  on the render-blocking stylesheet on every refresh, which is the round-trip that opened the
  window.

- **The Apple mark on the Download buttons.** It says what "Download for macOS" says, in the space
  before the words. The sibling sites carry the same glyph on the same button.

## [1.6.0] - 2026-09-04

### Added

- **Eleven more servers in the catalog.** MongoDB, DBHub, Kubernetes, Context7, Firecrawl, Exa,
  Tavily, Playwright, Supabase, Netlify and Apify. These are the first entries published by their
  own maintainers rather than by mgcrea, so each row now says whose it is.

  The write gate had to learn two things to hold across them. MongoDB, DBHub and Kubernetes name
  their switch as the thing it disables rather than the thing it allows, so a profile's write
  toggle is resolved against each server's own polarity instead of one assumed for all. Playwright,
  Supabase, Netlify and Apify take no argv at all, which leaves no variable for Bastion to set:
  those are gated by tool name instead, and the question of whether a server has a write path now
  reads both mechanisms rather than one.

  Their protocol dialect is measured rather than declared. A live handshake asking for 2026-07-28
  makes each server answer with its own newest, where asking for 2025-06-18 would only have echoed
  the request back; all eleven land on 2025-11-25.

- **An update path on Bastion's own server.** The window has had one since the catalog became
  editable — Check for updates, then Update to _x_ — and an agent driving Bastion through
  `bastion` had no way to reach it: `install_server` adds a catalog entry and refuses anything
  already in the list, so a server that was installed was a server nothing could move.

  Two tools, in the order the pane asks in. `check_server_update` runs npm's own `--dry-run`
  against the installed tree and writes nothing, so it sits on the read side of the write gate;
  the answer lands under `update` in `get_server`, and `list_servers` carries `update_available`
  on any row a check found a newer version for. `update_server` resolves the package at `latest`
  again and re-downloads it — which is also the retry for a download that failed and the repair
  for a tree npm would rebuild, because re-resolving is all any of those three ever did.

  Both report the state a version number alone gets wrong. With a minimum package age set, npm
  resolves `latest` to the newest version old _enough_, which can be older than what is installed
  — so `pinned-older` is its own machine-readable state and says which direction pressing on would
  go, rather than offering an update that is a downgrade.

  Neither runs on a timer. Bastion reaches the registry when something asks it to, and `update`
  reads `unchecked` until something has.

### Changed

- **The sidebar lists the clients you actually have.** Every client Bastion knows how to
  configure used to get a row whether or not the Mac had it, so most people were shown a list of
  editors they had never installed, each with a status dot reporting on a file that does not
  exist. The _Clients_ section now shows the installed ones and disappears entirely when there
  are none.

  Installed is asked of LaunchServices first, so an editor in `~/Applications` or on a second
  volume counts, and an editor installed this morning counts before it has written any config.
  The config directory is the fallback, for the two clients that are a command rather than an app.

  **Nothing about what can be wired has narrowed.** `wire_client` still resolves against the
  whole list, and wiring a client that is not installed yet is allowed — it writes the config
  that client will read on first launch. `list_clients` filters the same way the sidebar does but
  then says what it left out, naming the absent ids in `not_installed` rather than dropping them
  silently; `include_not_installed` asks for their full rows, with the paths their configs would
  live at. A window can afford to say nothing about a client you do not have; an agent deciding
  what it may wire cannot.

### Fixed

- **`scripts/builtin-check.sh` honours `BASTION_PORT`.** It read the variable for its own requests
  and never passed `-gatewayPort` to the build it launched, so on a machine already running Bastion
  the build under test failed to bind, every assertion landed on the other copy, and the run failed
  reporting that its own fixture profiles did not exist. `audit-listener.sh` had already been fixed
  for this; this is the same one line.

### Internal

- `scripts/discover-servers.mjs` enumerates what npm has that the catalog does not, ranked by
  last-month downloads with deprecated packages dropped, so the catalog has a way to notice what
  it is missing without somebody doing it by hand.

- A release job in CI. Everything below `make build-release` — build, sign, notarize, checksum,
  sign the update, create the release and attach its three assets — was run by hand on a
  developer's Mac through 1.5.0. The job follows Cupertino's, diverging in three places noted
  where they occur: the checksum is the bare digest because the website serves `/checksum` raw,
  the release body is the top section of this file rather than generated notes, and there is no
  Homebrew cask because there is no tap.

  It gains a version gate Cupertino has no need for. Bastion keeps four hand-edited copies of the
  version — both `project.pbxproj` configurations, the website's `APP_VERSION`, the first section
  of this file and the intro line naming the newest tag — and CI had never seen any of them. All
  four are checked against the tag, so a release commit that missed one is refused while the fix
  is still a commit and a re-tag. `DemoSeed.version` is deliberately not checked: it is the number
  the marketing captures show and is allowed to lag.

## [1.5.0] - 2026-09-04

### Added

- **LM Studio and Windsurf.** Two rows Cupertino had and this did not, which is the whole reason
  they are here: the two apps write into the same seven config files and the lists had drifted
  apart. `~/.lmstudio/mcp.json` and `~/.codeium/windsurf/mcp_config.json`, both strict JSON with
  servers under `mcpServers`.

  Both get the **bridge** rather than a URL, and not for Claude Desktop's reason. LM Studio
  demonstrably reaches remote servers — the config this was added from holds three — but every one
  of them is a bare `url` with no `type` and no header anywhere in the file, so the token-carrying
  half of what `.http` writes is the unverified half. Windsurf was not installed to check at all,
  and its documented remote shape is a `serverUrl` key this app does not write. A bridge entry
  spawns a process, which is a cost; an HTTP entry a client silently ignores is a client that does
  not work with nothing on either side saying why. Either row moves to `.http` once somebody has
  watched a header carry a token into it.

- **Two more servers in the catalog: iOS Device and CloudKit.** The catalog is now twenty-two
  entries, eleven children and eleven remote.

  **iOS Device** drives a physical iPhone or iPad over `xcrun devicectl` and a WebDriverAgent
  runner reached through CoreDevice's tunnel. It takes no credentials, so it has no auth modes,
  and a write gate guards the nine tools that actually touch the device. Bastion never runs the
  runner itself — that stays yours to start. It installs from `@mgcrea/mcp-ios-device`.

  **CloudKit** is split out of App Store Connect rather than folded into it: a separate service
  with its own host and its own credential — a static management token, not a minted JWT — so a
  second write gate on the App Store Connect entry would have described neither well. It installs
  from a local checkout under `MCP_ROOT` until `@mgcrea/mcp-cloudkit` is published, the same way
  iOS Device did until it was.

- **A + at the end of the Servers header.** The labelled button under the list stays the real
  affordance; this is a small unlabelled shortcut where the eye reaches the sidebar first. No ⌘N
  on it, since the button below already claims that, and its accessibility label spells out what
  the glyph alone cannot say to VoiceOver.

### Changed

- **Client and server rows draw real icons.** Each client row now asks LaunchServices for that
  app's actual icon at runtime, rather than bundling artwork that goes stale the next time
  somebody rebrands; a declared SF Symbol is the fallback for CLIs and for rows with no bundle id.
  The demo fixture pins the fallback unconditionally, so a marketing capture does not depend on
  which editors happen to be installed on the Mac that took it.

  Server rows move off origin onto **transport**, which is the question the icon was always
  answering: gears for built-in, a box for a local package, a cloud for somebody else's endpoint.
  Origin only ever drew a box for anything that was not built in, which meant a remote endpoint
  was drawn as a downloaded package.

- **The demo window is 764pt rather than 700.** That number is measured against the sidebar rather
  than chosen, and two more client rows is 64pt more sidebar.

- **The Swift half is under swift-format.** The JavaScript half has been formatted since the
  start and the Swift half had no formatter at all; 30 of its 65 files disagreed with the config
  now committed. The reformat is mechanical and is named in `.git-blame-ignore-revs`, so blame
  still points at whoever wrote each line. Nothing about the app changed.

## [1.4.1] - 2026-09-03

### Fixed

- **The sidebar is sorted alphabetically, with Bastion pinned to the top.** The list had followed
  the order of `servers.json` for catalog entries and gone alphabetical only for the ones you add
  yourself. That order is the catalog's rather than yours and nothing in the app ever shows it, so
  a sidebar of five servers read as shuffled: a name had to be scanned for instead of jumped to,
  and the more servers were installed the worse it got.

  Bastion's own entry stays first whatever its name would sort as. It is the app rather than one
  of the choices, and a control plane that moves down the list as servers are added and removed is
  one nobody can find twice.

## [1.4.0] - 2026-09-03

### Added

- **Ten more remote servers in the catalog.** GitHub, Notion, Linear, Sentry, Atlassian, Figma,
  Vercel, Cloudflare, Cloudflare Docs and Cloudflare Observability join Stripe as endpoints their
  own vendors operate: an https URL, the vendor's OAuth or token, Bastion holding the credential
  in the Keychain and writing the audit line. Nothing is installed and no process is started for
  any of them. The catalog is now twenty entries, nine children and eleven remote.

  Ten of the eleven carry a seeded dialect rather than a measured one. Every one of them refuses
  `initialize` without a credential, so `2025-11-25` is a starting point and the first real
  handshake through a profile is what measures it; Activity shows what was actually negotiated.
  Cloudflare Docs is the exception: it answers unauthenticated, so `make remote-live-check` now
  drives it through a real `tools/list`, the one call Stripe's 401 could never prove.

### Security

- **The gateway bounds what a connection costs before it presents a token.** A connection used
  to cost a dedicated thread the moment it was accepted, and the parser then waited for the rest
  of the request for as long as the peer cared to stay quiet. Nothing needed a token to do
  either. There is now a cap of sixty-four connections in flight — a further one is answered
  `503` with `Retry-After: 1` and spawns nothing — and a request that has not fully arrived in
  ten seconds is closed with `408`. Neither timer touches the wait on a child, which is the
  operation and is bounded by the supervisor. `make audit` holds sixty-four idle connections and
  sends half a header to assert both against the built app; `make unit` drives the deadline
  through the real parser on a socketpair, including the byte-at-a-time trickle a per-read
  timeout never catches.

- **The licence Worker's two public routes are rate-limited, and `/thanks` stops showing the key
  after a week.** `/thanks?session_id=` handed the key to anyone holding a checkout session id,
  forever — and that id lands in browser history, in the Referer of the link on the page, and in
  support screenshots. It is now limited per address and, a week after issue, says where the key
  was sent instead of what it is. `/license/resend` is limited per address too; it used to cost a
  D1 query per request for any address at all, since its only cooldown was on a customer's row.
  A limited request answers exactly as an unlimited one does, so nothing is learned from it.

  The webhook is tightened at the same time: the body is bounded before it is buffered rather
  than after, a signature timestamped more than a minute in the future is refused (Stripe's own
  libraries take the absolute difference, which quietly doubled the replay window), and a session
  that arrives without a `payment_status` is a shape error rather than a sale.

  The `Host` allowlist also loses `[::1]` and `::1`. They never matched — the check split on the
  colon — and the listener is IPv4 only, so nothing could have arrived under them; the rule now
  lives in `HTTPRequest.isLoopbackHost` where `make unit` tables it.

- **A spawned server's credentials are struck from its stderr.** stderr is relayed to the log
  verbatim, so a server that echoes its configuration on startup, or an API error quoting the
  token it was sent, would put a credential into the log pane — and, with auditing on, into the
  audit file that the secrets wall exists to keep them out of. Every credential value the child
  was spawned with is now redacted before the line reaches the log. Values shorter than eight
  characters are left alone, since striking a single digit would mangle far more than it protects.

- **Every embedded Node tarball is verified before it is extracted.** The build fetches a Node
  runtime to embed; it now checks each tarball against `nodejs.org`'s `SHASUMS256.txt` first, the
  same way the Sparkle zip is checked. A cached tarball that fails is deleted rather than kept, so
  the next run re-fetches it instead of failing forever on the same bad bytes.

### Changed

- **The download is 57% smaller — 110 MB to 48 MB.** The embedded Node dropped its `x86_64`
  slice, which was 118 MB before compression. A Release build of Bastion and `bastion-bridge` is
  arm64, so an Intel Mac could never launch the process that would spawn `node` in the first
  place — the slice was shipped to nobody. macOS 26 is the last release supporting Intel and
  Bastion already requires 26.0, so the window this could have mattered in was three Mac models
  wide before it closed.

- **The update dialog shows formatted release notes instead of raw markdown.** Sparkle renders
  the feed's description as HTML, and the appcast had been handed the CHANGELOG section as
  markdown — so notes like these used to arrive carrying literal `**` and `- ` in
  them. They are rendered now, and the feed is checked for well-formedness before it ships rather
  than leaving each installed copy's updater to discover it was not.

### Fixed

- **An audit log that cannot be written no longer reads as tampered with.** A record is sealed
  before its bytes land, so a disk that filled, a permission that changed or an immutable flag
  left the next record chained to a hash that was never on disk — a gap the verifier reported as
  a removed record, with nothing anywhere saying it was an I/O failure. The writer now appends a
  record only if it links to what is on disk, logs the failure with its reason, and has the main
  actor rewind and seal one record from origin `audit` naming the range that was lost. The file
  stays a contiguous chain: an I/O failure reads as intact with a declared hole, and tampering
  still reads as broken.
- **`bastion-bridge` explains a profile or server name that does not form a URL** instead of
  trapping on it. The gateway still resolves both against its closed table; this is only the
  sentence for a name with a space in it.
- **A persisted `ScreenshotMode` default can no longer put a release build into demo mode.**
  The screenshot arguments are read from the launch arguments only, which apply to one launch —
  a `defaults write` of the key used to enable demo mode on every launch, and the stage argument
  that must then be present would trap on every launch after it.
- **The Worker's handlers are tested, in workerd, against a real D1.** Every route — fulfilment,
  redelivery, the unpaid and malformed sessions, the mail that fails and the retry that sends,
  refunds partial and full, disputes created, lost and won, `/thanks` in every state and
  `/license/resend` in every state — had no test at all, for want of a `Request`, an `Env` and a
  database to hand them. `@cloudflare/vitest-pool-workers` supplies all three, the schema comes
  from the same migrations production runs, and the suite is in CI beside the script tests that
  assert the Node minter and the Worker produce byte-identical keys. Neither ran anywhere before.
  Workers Logs are switched on for the Worker as well: a fulfilment that failed used to leave no
  trace on this side at all.
- **Fresh npm publishes install again.** The embedded Node moves from 24.18.0 to 24.20.0, which
  carries npm 11.19.0 and its `min-release-age-exclude` setting. The npm that shipped before
  ignored the exclusion, so a package published in the last day reported `ENOVERSIONS` and read as
  if it did not exist.

## [1.3.2] - 2026-09-02

### Added

- **What a server costs the editors that connect to it.** Every client wired to a profile is sent
  every tool definition before it can call one, and holds them for the whole conversation. That is
  the largest fixed charge a shared gateway imposes, and nothing reported it: _Test_ already asked
  each server what it exposes and threw the size away. It now says. `prod/appstore-connect` is 85
  tools and about 26.2k tokens per connect with writes on; `prod/reddit` is 14 and about 3.3k.

  The step line and the profile row carry the total, and the check sheet gains a _Context cost_
  card naming the five heaviest tools — because what a reader can act on is which few tools carry
  the largest schemas, and a list of eighty-five buries that.

  Counted from the entry as it arrived on the wire, at four bytes to the token, with the profile's
  write gate already applied. Deliberately not compared against the ungated list: Bastion could
  compute that for a remote server and not for a child without restarting it, and a figure that
  appears on one transport and not the other is worse than one that appears on neither. A paginated
  list says "at least" rather than "about", since the check reads one page of an unknown number.

  This is not the number the Chat pane shows. That one measures what Bastion hands the on-device
  model after trimming each description, which is a smaller and different object; the card says so
  rather than leaving two token counts to be reconciled.

### Changed

- **`x-api` and `ovh-api` are now `x` and `ovh`.** Both upstream repos dropped the `-api` suffix
  and the catalog follows, down to the package names and binaries. X's variables lose it too:
  `X_API_BEARER_TOKEN` is `X_BEARER_TOKEN`, `X_API_CONFIG` is `X_CONFIG`, and so on through the
  write gate. OVHcloud's were already `OVH_*` and are untouched.

  Nothing migrates an existing install across the change, and the failure is quiet on both sides.
  A profile created under the old id keeps its directory and its Keychain entries under that name,
  with no catalog entry left to match it to; a client still pointing at `/s/<profile>/x-api` gets
  the gateway's own refusal, `no server 'x-api'`, which reads like the server was never installed.
  Install the server again under its new id, set its credentials, re-wire the clients, and then
  delete the profile left behind.

## [1.3.1] - 2026-09-01

### Fixed

- **A switched-off server is no longer written into client configs.** Switching a server off has
  always left the entries already in a client's config alone, deliberately: rewriting somebody's
  `.claude.json` on a toggle is a much larger action than the toggle looks, and an entry that fails
  with Bastion's own sentence beats one that silently vanished. But _Configure_ wrote from every
  profile regardless, so wiring a client for one server put every switched-off server back — and
  the pane audited a client as half-written, down to an amber dot in the sidebar, over an entry the
  gateway refuses to serve.

  `wire_client` had filtered these out since it shipped and the pane had not, so the app disagreed
  with its own tool about the same file. One rule now, used by both, plus `list_clients`: a client
  is wired to the servers that are switched on.

  An entry already in the file for a switched-off server keeps its row, dimmed and marked, because
  it is in the file whether the pane draws it or not and this is the only screen that reads the
  file. _Remove Bastion's entries_ still takes it out.

## [1.3.0] - 2026-09-01

### Added

- **npm joins the catalog.** Packages, versions, downloads, advisories, dist-tags, orgs, tokens and
  trusted publishing. It is the one server here with no auth modes to choose between, and not
  because it has a single credential: it starts with nothing configured and every packument, search
  and advisory read is public. So the choice is not among named modes but between setting
  `NPM_TOKEN` and letting it read the token `npm login` already wrote to `~/.npmrc`.

  `NPM_CONFIG_USERCONFIG` is offered as state for that reason. A profile that names no token
  quietly borrows the machine's own login, and two profiles are then one npm user wearing two
  names — the audit line would say which profile called, not who published.

  The writes are irreversible in npm's own terms, so the gate is not the only thing in front of
  them: publish and unpublish each offer a dry run, everything irreversible also wants an explicit
  `confirm: true`, and npm demands a fresh one-time password on every trusted-publisher call.

- **A variable that is a switch is offered as one.** Servers that read a boolean environment
  variable all parse it with the same four-word allowlist, so free text like `y` or `yeah` silently
  read as false — and on `UNIFI_PROTECT_VERIFY_TLS` that direction quietly stops checking a
  console's certificate. The catalog can now mark a variable boolean with a stated default, and the
  profile editor renders it as a three-way picker rather than a text field.

  Three ways rather than two because unset is a real state and not a synonym for off: it falls
  through to the server's own configuration, and only then to the default the picker names.

### Changed

- **Updates is its own pane in Settings, instead of the fourth card down General.** General is
  where the gateway port and the npm minimum release age live, and the update controls were below
  all of it. Automatic checking is off until asked for, so Check Now is the only way an unopted
  build ever looks at all — and it was the part hardest to find. The pane sits next to About, the
  two answering halves of one question: which build is this, and is there a newer one. It repeats
  the version in its first row and now says when the last check happened, which `UpdateController`
  had always recorded and nothing had ever shown.

- **The write gate is no longer a text field in the profile editor.** It has to stay in a server's
  variable list so the manifest generator can validate it, but it is owned by the profile's Writes
  toggle — so offering it as an ordinary field was a dead control whose value is overwritten at
  spawn, and one that could leave `profiles.json` reading as writes-on while the child actually ran
  with writes off. It is now excluded from the editor, `set_credential` and `upsert_profile` refuse
  to write it directly, and a value stored by an older build is dropped on load.

- **`recent_activity` had no ceiling on what it handed back.** One default call on a profile that
  records results measured 96 KB, roughly 24k tokens — more than this server's entire tool list. It
  now spends a 16 KB budget filling rows newest-first, truncates each echoed argument and result to
  1 KB, and says how many older entries it left out rather than silently cutting the reply. The
  default limit drops from 50 to 20 to match.

  Its own result is also no longer captured. The result _is_ the log, so recording it stored a copy
  of the log inside the log, and each call inflated the next: three consecutive calls measured 106,
  110 and 115 KB, climbing.

- **Builtin replies are no longer pretty-printed.** The pretty printer writes `"key" : "value"`
  with a space either side of the colon and spreads an empty array over three lines, measured at
  roughly a fifth of every response this server sends. Key order stays sorted, so what a caller
  reads is unchanged apart from the whitespace. The tool list itself is trimmed the same way: an
  empty `required` array and a `destructiveHint` that only ever restated `readOnlyHint` are no
  longer sent on every connect.

- **The menu bar glyph's hill runs under the wall again.** The fort's feet stopped 0.35 units
  inside the ridge, close enough to nothing that the hill read as cut to fit the wall rather than
  passing behind it. Narrowing the fort opens that clearance to 0.90.

### Fixed

- **Wiring a client could quietly undo a change made while Bastion was writing.** Every write into
  a client's configuration was a plain read-modify-write, free to land a merge computed from bytes
  a concurrent writer had already replaced — and one of the five configurations has a documented
  concurrent writer, since the ChatGPT app rewrites `~/.codex/config.toml` on launch. Because
  Bastion's entries carry a bearer token, a lost write does not merely drop a server: it leaves the
  client still pointing at the endpoint and failing to authenticate, which reads as Bastion being
  broken. Each write now records the file's size and modification date before reading, refuses if
  either moved, and re-reads and re-runs the whole operation — collision check included — rather
  than landing a stale merge.

- **OVHcloud and Keycloak had no documentation link.** Both are public repositories, but their
  catalog entries carried none, so the servers table rendered their names as plain text while every
  other server's linked. X API was also still marked unpublished after it went out to npm — an
  entry in that state makes Bastion refuse the install without ever contacting the registry.

## [1.2.1] - 2026-09-01

### Fixed

- **A modern client could handshake cleanly and then register no tools at all.** The 2026-07-28
  revision has every list result declare how long it may be cached and by whom, and a client
  validates the whole result against that schema — so an absent `ttlMs` is not weaker caching, it
  is a discarded tool list. Claude Code 2.1.251 reports it as `Invalid result for tools/list:
  ttlMs expected number, received undefined`. Modern list results now carry both fields; legacy
  ones still carry neither, because handing a 2025-11-25 client a field from a later revision is
  the same mistake pointing the other way.

  The scope is `private` rather than `public` because a Bastion listing is per _profile_, not per
  server: `allowWrites` decides which tools come back, so a shared cache would be free to serve
  the read-only profile's answer to the writing one.

- **The same symptom from the other end: a child's `listChanged: true` was passed straight
  through.** Bastion cannot honour it, and never could — one supervised instance serves several
  clients, so there is no single client a `list_changed` belongs to, and `Supervisor.received`
  drops those notifications on purpose. A modern client that believed the advertisement opened
  `subscriptions/listen`, got `-32601`, and dropped the whole connection rather than that one
  subscription. It is now advertised as `false`, and `resources.subscribe` is withdrawn for the
  same reason. An honest `false` costs a notification nobody was going to receive; the hopeful
  `true` cost every tool on the server.

  The sixty-second TTL above is what stands in for it: the client re-lists on its own schedule
  rather than being told when to.

- **Typing a profile name allocated a callback port for every prefix of it.** `ProfileEditor`
  called the function that _decides_ the port from its view body, once per keystroke, against a
  half-typed name — so typing `olouv` left a profile directory and a burnt port behind for `o`,
  `ol`, `olo` and `olou`. Worse, the first keystroke claimed the server's documented default,
  which pushed the profile the user actually meant onto a port their upstream app had never heard
  of, and OAuth logins came back `invalid redirect_uri parameter`. Reading and deciding are now
  separate calls: a view asks, and only a spawn decides.

## [1.2.0] - 2026-08-31

### Added

- **The audit log can be kept on disk.** Settings ▸ Activity turns on a durable log: append-only
  files under Application Support, readable only by you, with retention by age and by size. Off by
  default, and with it off nothing changes — the log stays a ring in memory, cleared when Bastion
  quits, which `make builtin` asserts against the real bundle.

  Whether that file carries arguments and results is a second switch, off on its own. Keeping a
  record of _which_ tools ran is a smaller thing to leave on disk than keeping what they were
  called with. A credential is never written either way: a tool whose argument _is_ the secret has
  its arguments withheld whatever the setting says, and the same canary that proves it cannot be
  read back through `recent_activity` now also proves it never reaches the file.

  **Each record carries a hash of the one before it**, so an edited field, a removed record or a
  truncated file can be detected — and the pane says exactly that much and no more. It catches
  tampering by something that does not know it is a chain; it is not proof against anyone who can
  write the file, because they can recompute it. Retention drops whole files at a time for the
  same reason: a chain cannot lose a record from the middle and still verify.

  This completes the hash chain that shipped unwired in 1.1.0.

- **The log can be exported, and signed if you want it.** Export writes the log alongside a
  manifest naming each file, its record count and its digest. The count is the part that matters:
  a chain cannot detect its own truncation, because cutting off the end leaves a shorter chain
  that still verifies. The signature goes beside the manifest rather than inside it, because a
  signature written into the bytes it signs makes what was signed ambiguous.

  Signing is optional and off unless asked for. It proves an export came from this Mac and was not
  altered afterwards; it does not prove the log was not curated before it was signed, and it means
  nothing to someone who has not been given the key some other way — so the pane shows a
  fingerprint to send them once. A new Mac makes a new key, and exports already signed keep
  verifying against the old one.

- **The Activity log has a search.** It matches the tool name, the profile and the arguments and
  results a call carried, so "which call touched order 992" is answerable without reading the
  feed. A row whose match falls past the truncated preview opens itself, rather than appearing in
  the results with no visible reason for being there.

- **Logs and Settings are one click from the menu bar.** Two glyphs beside Quit, with ⌘L and ⌘,
  while the panel is open. The log is the one destination the panel argues for: every line in it
  is a count of calls, and "what were those calls" is the question the summary raises and cannot
  answer.

### Changed

- **The recording settings have a pane of their own.** What the live log keeps, what an agent may
  read back, whether any of it survives a quit, and how long it is kept are four questions with
  one subject, and they had outgrown a section in General. The per-profile override stays beside
  that profile's write gate, where it is the exception rather than the default.

## [1.1.0] - 2026-08-31

### Added

- **The menu bar icon says whether anything is running.** The curtain wall moves out of the app
  icon and becomes the menu bar's own state: the wall stands off the fort while at least one
  server is live, and the bare fort means nothing is. It is the one piece of status worth having
  without opening anything, and it was previously a sentence you had to open the popover to read.

### Changed

- **The menu bar popover is a panel, not a list of menu items.** It carries the version beside
  the name, the gateway's state as a glyph rather than a sentence, and a capped list of what is
  running. A menu answers "what is happening right now" at a glance; it had grown rows that were
  not a glance.

- **Add Server and Check for Updates left the popover.** Adding a server is an action with a
  window behind it, so it lives on the main window's own Add button (⌘N). Checking for updates is
  a thing you do once, so it sits in Settings ▸ Updates beside the standing preference it belongs
  with. Neither has a row in the menu any more.

### Fixed

- **The licence terms said the audit log records neither arguments nor results.** It records
  arguments by default, and results for a profile that asks for them. The sentence was inherited
  from a sibling project where it is true, and it was wrong here in the one document a buyer
  agrees to at checkout. What replaces it is stronger than a blanket denial: a tool whose
  argument _is_ the credential has its arguments withheld whatever the setting.

- **A Release build can no longer answer the licence question from a preference.** The screenshot
  pipeline reads `ScreenshotMode` from `UserDefaults`, which is deliberately not `#if DEBUG` —
  the store plates are captured from a Release build. The licence check now consults that path
  only under `#if DEBUG`, so what a shipped binary reports comes from a signature and nothing
  else. Nothing set the flag, so no build ever granted a licence this way; the guard is there
  because the line that would change that is one line, in a file nobody reads as
  security-sensitive.

### Internal

- A tamper-evident hash chain for the audit log (`AuditChain.swift`) is present but not yet
  wired to anything, and is deliberately not announced above.
- An App Store screenshot pipeline with fixed, fixture-seeded state, and a golden set to
  regression-check it against.

## [1.0.0] - 2026-08-31

First release.

### Added

- **One supervised server process per profile, instead of one per editor.** Every MCP client
  that wants a server spawns its own copy, so three editors mean three processes holding three
  copies of the same credential. Bastion runs one, behind a gateway on `127.0.0.1`, and clients
  reach it at `/s/<profile>/<server>`. A profile names a credential set — `prod/shopify`,
  `rgis/keycloak` — so the same server can serve two accounts without either knowing about the
  other.

  Children are started on demand, backed off when they crash, tripped out by a circuit breaker
  when they crash repeatedly, and stopped after half an hour idle.

- **Credentials live in the Keychain, and nothing reads them back.** Bastion holds the secrets
  its children need and hands them over at spawn. Nothing in the app, and nothing any client can
  call, returns a credential once set. The built-in server can say which secrets a profile has;
  it cannot say what they are.

- **The gateway binds loopback and refuses anything that is not local.** It validates `Origin`
  and `Host` on every request and requires a per-client bearer token. Those are not preferences:
  `make audit` asserts all five rules against the built binary, because CVE-2025-49596 was
  exactly this shape — a localhost MCP listener with no CSRF protection that a visited web page
  could reach and execute code through.

- **Both protocol eras, translated.** Bastion serves modern clients that send per-request
  `_meta` with no handshake, and legacy clients that expect an `initialize` handshake, in front
  of children that are all legacy. `make dialect` asserts the translation, including the exact
  status codes a dual-era client branches on.

- **Remote MCP servers over HTTP and SSE, with OAuth.** A remote endpoint is fronted like any
  other server, so a client sees no difference between something running on your Mac and
  something running on Stripe's. The callback listener is audited on the same terms as the
  gateway.

- **An editable catalog, and on-demand installation.** Nine servers ship seeded, and the list is
  yours to add to, remove from and switch off. Installing is a separate step from adding, so a
  failed download leaves something to retry rather than a half-added entry. A minimum package
  age can be set in Settings — npm can refuse versions published too recently, which is the
  window in which a compromised release tends to get caught.

- **Client wiring that leaves the rest of the file alone.** Claude Code, Claude Desktop, Visual
  Studio Code and Codex are wired from the Clients pane, including the three surfaces Codex
  shares in one TOML config. `make wiring-check` asserts the property that matters: after
  Bastion writes one key, every other byte in somebody's config is identical. Hand-configured
  entries are shown rather than silently overwritten, and stdio-only hosts reach the gateway
  through the bundled `bastion-bridge`.

- **Every call is recorded, and the record has limits.** The Activity window shows which
  profile, which method, which tool and how long, with the arguments a tool was called with.
  A profile can record results too, or names only. Capture sits behind a secrets wall and a
  size cap: a tool whose argument _is_ the credential — `set_credential` — has its arguments
  withheld whatever the setting, because a naive capture would write a Keychain secret into a
  feed the built-in server hands back to a model. Nothing is written to disk, and none of it
  leaves your Mac.

- **Bastion manages itself, through its own MCP server.** An agent can install servers, set
  credentials, wire clients and probe a profile. It ships disabled and takes three deliberate
  acts to reach, it obeys the same per-profile write gate as everything else, and it cannot
  switch itself off or delete itself.

- **A Chat pane, for trying a server's tools by hand.** Calling a tool yourself is how you find
  out whether a server works before wiring an assistant to it.

- **Licensing, verified offline.** A key is an Ed25519 signature the app checks locally in
  microseconds; there is no activation server and no way to add one without breaking what
  `make audit` asserts. A thirty-minute trial, started by hand and held in memory, runs every
  server at full function. The relay is what is licensed: Bastion's own server, and the write
  gates, are outside the gate on purpose. See [docs/licensing.md](docs/licensing.md).

- **Updates, off until you say otherwise.** Sparkle is pinned and checksum-verified, and the
  updater is not built at all until you opt in — so a Bastion nobody has said yes to has never
  resolved a name. It is the only outbound connection the app makes on its own account.

### Notes

- Requires macOS 26 or later.
- The app ships with no entitlements file at all. Spawning children and binding loopback need
  none.

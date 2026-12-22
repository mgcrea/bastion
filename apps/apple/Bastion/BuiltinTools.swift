import Foundation

/// The tools `BuiltinServer` exposes, and what they do.
///
/// Every one of these delegates to the store method the window already calls.
/// That is the whole design: `remove_server` goes through `ServerStore.remove`,
/// so it stops the children, sweeps the Keychain and deletes the downloaded code
/// in exactly the order the confirmation dialog promises. A tool that
/// reimplemented any of that would be a second copy of a cascade that can drift
/// from the first, and the drift would be invisible until somebody's credential
/// was left behind in the Keychain.
@MainActor
enum BuiltinTools {

  // MARK: - Failures

  /// Refusals a model can act on.
  ///
  /// Written as sentences rather than codes because they come back inside the
  /// tool result, addressed to whatever is reading it: "turn on Allow writes for
  /// this profile" is something an agent can relay to a person, and `EPERM` is
  /// not.
  enum ToolError: LocalizedError {
    case unknownTool(String)
    case missingArgument(String)
    case badArgument(name: String, expected: String)
    case writesDisabled(String)
    case refusedBuiltin(String)
    case noSuchServer(String)
    case nothingToUpdate(String)
    case notInstalled(String)
    case notPublished(id: String, package: String)
    case noSuchProfile(profile: String, server: String)
    case noSuchClient(id: String, known: [String])
    case unknownVariable(variable: String, server: String)
    case wireRefused(String)
    case lockdownRefused(String)
    case catalogID(String)
    case wouldRedirectCredentials(id: String, profiles: Int)
    case retiredLazyTools

    var errorDescription: String? {
      switch self {
      case .unknownTool(let name):
        return "'\(name)' is not a tool this server has"
      case .missingArgument(let name):
        return "'\(name)' is required"
      case .badArgument(let name, let expected):
        return "'\(name)' should be \(expected)"
      case .writesDisabled(let tool):
        return
          "'\(tool)' changes Bastion's configuration, and this profile's write gate is off. Turn "
          + "on \"Allow writes\" for this profile in Bastion, or use a profile that has it."
      case .refusedBuiltin(let action):
        return
          "Bastion's own server cannot \(action) itself — that would leave no way to undo it from "
          + "here. Do it in the Bastion window instead."
      case .noSuchServer(let id):
        return "'\(id)' is not in your server list"
      case .nothingToUpdate(let id):
        return
          "'\(id)' has no code Bastion downloaded, so there is nothing to update. Bastion's own "
          + "server is the running app — it updates with the app — and a remote server runs on "
          + "somebody else's machine."
      case .notInstalled(let id):
        return
          "'\(id)' has no code on disk yet, so there is no installed version to compare against. "
          + "Call update_server to download it."
      case .notPublished(let id, let package):
        return
          "'\(id)' is not published to npm, so there is no registry to ask about \(package). It "
          + "resolves only against a local checkout in a Debug build."
      case .noSuchProfile(let profile, let server):
        return "there is no profile '\(profile)' for '\(server)'"
      case .noSuchClient(let id, let known):
        // The known ids are passed in rather than read here: `errorDescription`
        // is nonisolated and `ClientWiring.all` is not.
        return
          "'\(id)' is not a client Bastion knows how to configure — try "
          + known.joined(separator: ", ")
      case .wireRefused(let why):
        // `ClientWiring.WireError` already says what happened and what a person
        // would change. This adds the half only a caller of this tool can act
        // on, rather than making the pane's alert talk about arguments.
        return "\(why) To replace them anyway, call wire_client again with force: true."
      case .lockdownRefused(let why):
        return "\(why) To do it anyway, call set_client_lockdown again with force: true."
      case .catalogID(let id):
        return
          "'\(id)' is a catalog server, and a custom server cannot take its id. Choose another id."
      case .wouldRedirectCredentials(let id, let profiles):
        return
          "'\(id)' has \(profiles) profile\(profiles == 1 ? "" : "s"), and the credentials they "
          + "hold go wherever '\(id)' points. Redefining it from a tool could send them somewhere "
          + "else, so it is done in the Bastion window, or after its profiles are removed."
      case .retiredLazyTools:
        // Refused rather than ignored: an agent that learned to pass this would
        // otherwise go on believing it had changed something.
        return
          "'lazy_tools' is no longer a per-server setting, so nothing was changed. Loading tools "
          + "on demand is one switch in Bastion's Settings › General, and Bastion decides per "
          + "server whether a listing is big enough to be worth it. Call again without it."
      case .unknownVariable(let variable, let server):
        return
          "'\(server)' does not read a variable called '\(variable)'. Bastion passes only the "
          + "variables a server's definition lists, so setting it would have no effect."
      }
    }
  }

  // MARK: - The table

  /// One tool, as declared to a client.
  private struct Declaration {
    let name: String
    let title: String
    let description: String
    let properties: [String: Any]
    let required: [String]
    /// Whether it changes anything. Mutating tools are not merely refused when
    /// the profile's gate is off — they are absent from `tools/list` entirely,
    /// so a model never plans around a tool it cannot use.
    let mutates: Bool

    init(
      _ name: String, title: String, _ description: String,
      properties: [String: Any] = [:], required: [String] = [], mutates: Bool = false
    ) {
      self.name = name
      self.title = title
      self.description = description
      self.properties = properties
      self.required = required
      self.mutates = mutates
    }

    var json: [String: Any] {
      // Both omissions below are about what `tools/list` costs every client on
      // every connect. They drop no information: an absent `required` means the
      // same as an empty one, and `destructiveHint` is only meaningful when
      // `readOnlyHint` is false — on a read tool it is a byte-for-byte
      // restatement of the line above it.
      var schema: [String: Any] = ["type": "object", "properties": properties]
      if !required.isEmpty { schema["required"] = required }

      var annotations: [String: Any] = ["readOnlyHint": !mutates]
      if mutates { annotations["destructiveHint"] = true }

      return [
        "name": name,
        "title": title,
        "description": description,
        "inputSchema": schema,
        "annotations": annotations,
      ]
    }
  }

  private static func schema(_ type: String, _ description: String) -> [String: Any] {
    ["type": type, "description": description]
  }

  private static let table: [Declaration] = [
    // MARK: Read

    Declaration(
      "list_servers", title: "List servers",
      "Every server in this Bastion's list: whether it is enabled, whether its code is "
        + "installed, how many profiles it has and how many instances are running."),

    Declaration(
      "get_server", title: "Describe a server",
      "One server in full: the package it comes from, the protocol it speaks, its write gate, "
        + "and every environment variable it reads with whether that variable is required and "
        + "whether it is a secret.",
      properties: ["id": schema("string", "The server id, as listed by list_servers.")],
      required: ["id"]),

    Declaration(
      "check_server_update", title: "Check a server for updates",
      "Ask npm what it would install for a server whose code is already downloaded, without "
        + "writing anything: no tree is touched and no version changes. Bastion never polls for "
        + "this on a timer, so the answer is only ever as fresh as the last time something "
        + "asked. The check runs in the background — poll get_server for 'update'.",
      properties: ["id": schema("string", "The server id, as listed by list_servers.")],
      required: ["id"]),

    Declaration(
      "list_catalog", title: "List the catalog",
      "Servers Bastion ships a definition for that are not in your list yet. These can be added "
        + "with install_server by id alone."),

    Declaration(
      "list_profiles", title: "List profiles",
      "Every profile: its server, whether its write gate is on, its non-secret values, which of "
        + "its secrets are set, and anything still missing before it can start. Secret VALUES are "
        + "never returned.",
      properties: [
        "server": schema("string", "Optional. Only profiles for this server id.")
      ]),

    Declaration(
      "list_workspaces", title: "List workspaces",
      "Every workspace: the folders it was given, the project folders those resolve to right "
        + "now, and the profiles scoped to it. A profile in any workspace is left out of every "
        + "client's global list and written only for those folders: into Claude Code's project "
        + "blocks, and into the .codex/config.toml, .grok/config.toml and "
        + ".agents/plugins/bastion folder Codex, Grok Build and Antigravity read there. "
        + "'global_in' maps a profile id to the client ids that also get it in their global "
        + "list, in every folder, as if it were in no workspace."),

    Declaration(
      "list_skills", title: "List skills",
      "Every skill in every skill source: its id ('<source>:<skill>'), whether it is valid and "
        + "why not, the skills folders it is linked into, and the workspaces it is scoped to. "
        + "Also lists the folders skills can be linked into, with their ids. 'linking' says "
        + "whether this build actually links skills into real folders: when false, edits are "
        + "saved but nothing on disk changes. 'repositories' lists each repository skills "
        + "folder in view, with what it leaves alone: collisions, links Bastion did not make "
        + "('unadopted'), links into an unavailable source, shadowed skills, and failures."),

    Declaration(
      "list_skill_sources", title: "List skill sources",
      "The folders Bastion reads skills from, in precedence order, and whether each is present."),

    Declaration(
      "list_clients", title: "List clients",
      "The MCP clients on this Mac that Bastion can configure, and whether each one's config "
        + "currently points at Bastion. Clients Bastion knows but this Mac does not have are "
        + "named in 'not_installed' rather than listed in full, because there is nothing to "
        + "report about a config file that does not exist. Every id in either place is wirable.",
      properties: [
        "include_not_installed": schema(
          "boolean",
          "List the absent clients in full too, with their would-be config paths. Off by "
            + "default.")
      ]),

    Declaration(
      "status", title: "Bastion status",
      "The gateway's port and version, the licence state, whether loading tools on demand is "
        + "on, and every supervised instance running right now with its pid, uptime, attached "
        + "clients and call count."),

    Declaration(
      "server_stats", title: "Usage statistics",
      "How much your profile has actually used each server: calls, failures, bytes returned and "
        + "response times, per day and per tool, from Bastion's usage rollup. Counts only — it "
        + "holds no arguments, no results and no resource paths. Other profiles' figures are not "
        + "returned.",
      properties: [
        "window": schema(
          "string", "How far back. 'today', '7d', '30d' or '90d'. Default '7d'."),
        "server": schema("string", "Optional. Only this server id."),
        "top": schema(
          "integer", "How many server and tool rows. Default 5, max 20."),
      ]),

    Declaration(
      "recent_activity", title: "Recent activity",
      "Bastion's recent log: which profile, which method, and the name of whatever each request "
        + "reached for. Your own profile's lines also carry the arguments they were called with, "
        + "and their results if this profile records those. Credentials are never recorded. "
        + "Other profiles' lines never carry arguments or results.",
      properties: [
        "limit": schema(
          "integer",
          "How many entries, newest last. Default 20, max 500. A long reply is trimmed to a byte "
            + "budget, oldest first, and says so."),
        "origin": schema("string", "Optional. Only lines from this '<profile>/<server>'."),
      ]),

    // MARK: Write

    Declaration(
      "enable_server", title: "Enable a server",
      "Let a server answer again. Nothing is downloaded and no profile changes.",
      properties: ["id": schema("string", "The server id.")],
      required: ["id"], mutates: true),

    Declaration(
      "disable_server", title: "Disable a server",
      "Stop a server answering and shut down any instance of it that is running. Its profiles, "
        + "their credentials and its downloaded code are all kept — this is 'not right now', not "
        + "'never again'. Clients Bastion configured lose their entries for it, and get them back "
        + "when it is enabled again.",
      properties: ["id": schema("string", "The server id.")],
      required: ["id"], mutates: true),

    Declaration(
      "install_server", title: "Install a catalog server",
      "Add a server from Bastion's catalog to this install's list and start downloading its code. "
        + "The download runs in the background; poll list_servers for 'installed'.",
      properties: ["id": schema("string", "A catalog id, as listed by list_catalog.")],
      required: ["id"], mutates: true),

    Declaration(
      "update_server", title: "Update a server",
      "Re-download a server already in your list, resolving its package at 'latest' again. This "
        + "is also how an install that failed is retried, and how a dependency tree npm would "
        + "rebuild is repaired. Anything running from this server is stopped when the new code "
        + "lands, because the code it was running is no longer the code on disk. The download "
        + "runs in the background; poll list_servers for 'installed_version'. Call "
        + "check_server_update first if you want to know what it would move to.",
      properties: ["id": schema("string", "The server id, as listed by list_servers.")],
      required: ["id"], mutates: true),

    Declaration(
      "add_custom_server", title: "Add a custom server",
      "Add any MCP server, as either an npm package or a remote https endpoint. Give npm_name "
        + "for one Bastion runs, or url for one somebody else runs — never both. Bastion runs a "
        + "package by package and bin name, never by command line, so there is no way to specify "
        + "arguments or a path; and a url must be https to a public host, or http(s) to the literal "
        + "127.0.0.1 or [::1] for a server on this machine (never Bastion's own port). localhost, "
        + "private, link-local and names resolving to them are refused. A catalog server's id, "
        + "or the id of a server that already has profiles, is refused too. A remote server that "
        + "signs its users in takes oauth: true and needs no variables; each profile then signs "
        + "in from the Bastion window.",
      properties: [
        "id": schema("string", "Kebab-case. Becomes a URL path segment and a directory name."),
        "display_name": schema("string", "Shown in the window."),
        "summary": schema("string", "One line describing what it does."),
        "npm_name": schema(
          "string", "The npm package, e.g. '@scope/mcp-thing'. Omit for a remote server."),
        "bin_name": schema("string", "The bin entry to run. Optional; resolved from the package."),
        "url": schema(
          "string",
          "For a REMOTE server: the https endpoint, e.g. 'https://mcp.example.com', or "
            + "'http://127.0.0.1:<port>/mcp' for one on this machine. Nothing is "
            + "installed and no process is started. Every variable then needs a header, because "
            + "there is no environment to put it in."),
        "docs_url": schema("string", "Optional documentation URL."),
        "oauth": schema(
          "boolean",
          "REMOTE servers only: the server signs its users in with OAuth (it answers 401 with a "
            + "WWW-Authenticate naming resource_metadata, or serves "
            + "/.well-known/oauth-protected-resource). Bastion runs the flow and holds the "
            + "token; a person signs each profile in from the window, never from here. Any "
            + "secret variable not marked required becomes the alternative to signing in."),
        "dialect": schema(
          "string",
          "Optional MCP revision the server speaks. Defaults to 2025-11-25, which is what an SDK "
            + "built this year negotiates."),
        "write_gate": schema(
          "string",
          "Optional env var that turns the server's destructive tools on. Package servers only — "
            + "a remote server has no environment."),
        "write_tools": [
          "type": "array", "items": ["type": "string"],
          "description":
            "REMOTE servers only, and the counterpart to write_gate: tool names Bastion will not "
            + "forward while the profile's write gate is off. A filter over what Bastion sends, "
            + "never a promise about what the server refuses — the credential's own scopes are "
            + "the real limit.",
        ],
        "state_env": [
          "type": "array", "items": ["type": "string"],
          "description":
            "Optional env vars naming on-disk state. Bastion redirects each into the profile's "
            + "own directory so two profiles never share one token file.",
        ],
        "env": [
          "type": "array",
          "description":
            "The environment variables the server reads, or for a remote server the headers it "
            + "takes. Optional: a server with nothing to set, or one that signs in with oauth, "
            + "lists none.",
          "items": [
            "type": "object",
            "properties": [
              "name": schema("string", "UPPER_SNAKE_CASE."),
              "required": schema("boolean", "Whether the server cannot start without it."),
              "secret": schema(
                "boolean", "Whether it holds a credential. Secrets go to the Keychain."),
              "description": schema("string", "What it is, for whoever fills it in."),
              "header": [
                "type": "object",
                "description":
                  "REMOTE servers only, and required for every one of their variables: the header "
                  + "this value becomes. Without one it would be stored and never sent.",
                "properties": [
                  "name": schema("string", "Header name, e.g. 'Authorization'."),
                  "format": schema(
                    "string",
                    "Template containing {value}, e.g. 'Bearer {value}', so the profile holds the "
                      + "credential and not the scheme."),
                ],
                "required": ["name", "format"],
              ],
            ],
            "required": ["name"],
          ],
        ],
      ],
      required: ["id", "display_name"], mutates: true),

    Declaration(
      "remove_server", title: "Remove a server",
      "Delete a server, its profiles, their credentials in the Keychain and its downloaded code. "
        + "All four together and irreversibly. To stop a server temporarily use disable_server.",
      properties: ["id": schema("string", "The server id.")],
      required: ["id"], mutates: true),

    Declaration(
      "upsert_profile", title: "Create or update a profile",
      "Create a profile or change an existing one. Values given here are NON-SECRET configuration "
        + "and are written to disk — use set_credential for anything a server's definition marks "
        + "secret.",
      properties: [
        "name": schema("string", "Kebab-case, unique within the server. E.g. 'prod'."),
        "server": schema("string", "The server id this profile is for."),
        "values": [
          "type": "object",
          "description":
            "Non-secret variables, as a name-to-value map. Merged into what is already there; a "
            + "variable set to an empty string is cleared.",
          "additionalProperties": ["type": "string"],
        ],
        "allow_writes": schema(
          "boolean",
          "Whether this profile may use the server's destructive tools. Per profile, never "
            + "global."),
      ],
      required: ["name", "server"], mutates: true),

    Declaration(
      "remove_profile", title: "Remove a profile",
      "Delete a profile and every credential it owns in the Keychain.",
      properties: [
        "name": schema("string", "The profile name."),
        "server": schema("string", "The server id."),
      ],
      required: ["name", "server"], mutates: true),

    Declaration(
      "rename_profile", title: "Rename a profile",
      "Give a profile a new name. Its credentials, sign-ins, workspaces and usage history move "
        + "with it, and every client Bastion configured is rewired to the new endpoint. The "
        + "client's entry key and tool names change with it, so permission rules naming the old "
        + "ones stop matching, and a client configured by hand keeps the old endpoint. Renaming the profile this call "
        + "came through answers, then every later call on that session finds no profile, and "
        + "some clients only pick up the new entry after a restart.",
      properties: [
        "name": schema("string", "The profile's current name."),
        "server": schema("string", "The server id."),
        "new_name": schema("string", "Kebab-case, unique within the server."),
      ],
      required: ["name", "server", "new_name"], mutates: true),

    Declaration(
      "upsert_workspace", title: "Create or update a workspace",
      "Create a workspace or replace one by name, then rewire every configured client. A folder "
        + "inside a git repository means the whole repository. Any other folder means itself "
        + "plus every repository up to three levels below it. Profiles listed here leave every "
        + "client's global list, and only Claude Code, Codex, Grok Build and Antigravity get "
        + "them, in those folders, unless 'global_in' also makes one global in some clients.",
      properties: [
        "name": schema("string", "Kebab-case, e.g. 'rgis'."),
        "folders": [
          "type": "array", "items": ["type": "string"],
          "description": "Absolute folder paths. Replaces the current list.",
        ],
        "profiles": [
          "type": "array", "items": ["type": "string"],
          "description":
            "'<profile>/<server>' ids, as list_profiles shows them. Replaces the current list.",
        ],
        "skills": [
          "type": "array", "items": ["type": "string"],
          "description":
            "Optional. Skill ids, as list_skills shows them, linked only into these folders' "
            + "repositories. Replaces the current list when given; left as is when omitted.",
        ],
        "global_in": [
          "type": "object",
          "additionalProperties": ["type": "array", "items": ["type": "string"]],
          "description":
            "Optional. Profile id → client ids, as list_clients shows them, that ALSO get that "
            + "profile in their global list, in every folder: the way to give a workspace "
            + "profile to Claude Desktop without moving it to Everywhere. Keys must be in "
            + "'profiles'. Replaces the current map when given; left as is when omitted, "
            + "except that profiles no longer listed lose their entry.",
        ],
      ],
      required: ["name", "folders", "profiles"], mutates: true),

    Declaration(
      "remove_workspace", title: "Remove a workspace",
      "Delete a workspace and rewire. Its profiles become global again.",
      properties: ["name": schema("string", "The workspace name.")],
      required: ["name"], mutates: true),

    Declaration(
      "update_skill", title: "Link skills into folders",
      "Set the skills folders skills are linked into, by target id as list_skills shows them "
        + "('shared', 'claude-code', ...). Without an id, sets the default every skill follows "
        + "unless it overrides it. With an id, sets that skill's override: an empty list "
        + "unlinks it everywhere, and follow_default drops the override instead. "
        + "A skill scoped to a workspace, or from a source with folders, is linked only there, "
        + "whatever this says.",
      properties: [
        "id": schema(
          "string", "Optional. The skill id, e.g. 'global:reply-as-olivier'. Absent: the default."),
        "targets": [
          "type": "array", "items": ["type": "string"],
          "description": "Target ids, replacing the current list.",
        ],
        "follow_default": schema(
          "boolean", "Optional, with an id: drop its override and follow the default."),
      ],
      mutates: true),

    Declaration(
      "upsert_skill_source", title: "Add a skill source",
      "Add a folder of skills, or one skill folder, as a source. A skill already linked from it "
        + "into a global skills folder keeps that place. One linked only in repositories is "
        + "scoped to a workspace only when every repository that workspace reaches already "
        + "links it (the smallest such workspace), and then gets its missing .agents/skills "
        + "half. Links in repositories Bastion did not make are left alone and reported, never "
        + "removed. Every other skill follows the default folders (see update_skill). "
        + "Adding a folder that is already a source changes nothing but its folders, when "
        + "given; one inside a source, or containing one, is refused.",
      properties: [
        "path": schema("string", "Absolute path, or a path under ~."),
        "name": schema(
          "string",
          "Optional. The source's name, the first half of each of its skill ids "
            + "('<name>:<skill>'): lowercase letters, digits and hyphens. Defaults to the "
            + "folder's name. Ignored for a folder that is already a source."),
        "folders": [
          "type": "array", "items": ["type": "string"],
          "description":
            "Optional. Link every skill of this source into these folders only, resolved as a "
            + "workspace's are (a repository, or every repository under a plain folder), and "
            + "into no global skills folder: for skills that belong to one checkout. No "
            + "workspace is needed. Given for an existing source, replaces its folders; an "
            + "empty array makes it an ordinary source again. Absent keeps them.",
        ],
      ],
      required: ["path"], mutates: true),

    Declaration(
      "remove_skill_source", title: "Remove a skill source",
      "Remove a source and every link Bastion made into it. The folder itself is not touched.",
      properties: ["name": schema("string", "The source name, as list_skill_sources shows it.")],
      required: ["name"], mutates: true),

    Declaration(
      "set_credential", title: "Set a credential",
      "Put a secret into the Keychain for one profile. Write-only: no tool returns a credential, "
        + "and this one cannot read back what it wrote.",
      properties: [
        "profile": schema("string", "The profile name."),
        "server": schema("string", "The server id."),
        "variable": schema(
          "string", "The variable name, which must be one the server's definition lists."),
        "value": schema("string", "The secret. Stored in the Keychain, never written to disk."),
      ],
      required: ["profile", "server", "variable", "value"], mutates: true),

    Declaration(
      "wire_client", title: "Wire a client",
      "Write Bastion's entries into a client's MCP config, so it reaches these profiles over the "
        + "gateway instead of spawning its own servers. The client's other entries are left alone "
        + "and a backup is written first. What lands in the file is a revocable loopback token, "
        + "never a credential.",
      properties: [
        "client": schema(
          "string",
          "The client id, from either list_clients' rows or its 'not_installed' ids — wiring a "
            + "client that is not installed yet is allowed, and writes the config it will read."),
        "profiles": [
          "type": "array", "items": ["type": "string"],
          "description":
            "Optional '<profile>/<server>' ids to wire. Defaults to every profile Bastion can "
            + "serve: its server enabled and its credentials set.",
        ],
        "force": schema(
          "boolean",
          "Overwrite entries the config already has under those names that Bastion did not "
            + "write. Off by default, and wiring is refused rather than silently replacing a "
            + "server the user configured themselves."),
      ],
      required: ["client"], mutates: true),

    Declaration(
      "unwire_client", title: "Unwire a client",
      "Remove Bastion's entries from a client's config, leaving everything else in the file "
        + "untouched. A backup is written first.",
      properties: ["client": schema("string", "The client id.")],
      required: ["client"], mutates: true),

    Declaration(
      "set_client_lockdown", title: "Allow only Bastion",
      "Turn Only Bastion on or off for a Claude Code client. On writes "
        + "disableClaudeAiConnectors and an allowedMcpServers list into that profile's "
        + "settings.json: Bastion's endpoint plus every other server already in its .claude.json, "
        + "so servers added by plugins, claude.ai connectors and a repository's .mcp.json are "
        + "blocked. Only those two keys change and a backup is written first. Hygiene, not a "
        + "security boundary: a project's own settings can widen the list.",
      properties: [
        "client": schema(
          "string", "A Claude Code client id: 'claude-code' or 'claude-code@<name>'."),
        "on": schema(
          "boolean",
          "True to turn it on or bring it up to date, false to remove what Bastion wrote."),
        "force": schema(
          "boolean",
          "Replace values set by hand for those two keys (on), or remove keys edited since "
            + "Bastion wrote them (off). Off by default."),
      ],
      required: ["client", "on"], mutates: true),
  ]

  /// What `tools/list` returns.
  ///
  /// The gate hides rather than refuses. A model handed a tool it will always be
  /// refused for will plan around it and then report a failure the person cannot
  /// act on; a model that never saw the tool asks for what it needs instead.
  static func declarations(allowWrites: Bool) -> [[String: Any]] {
    table.filter { allowWrites || !$0.mutates }.map(\.json)
  }

  // MARK: - Dispatch

  /// `caller` is the `<profile>/<server>` the request arrived on, used by
  /// `recent_activity` to scope what it will report. Optional so a caller with
  /// no profile context reads nothing profile-shaped rather than everything.
  static func invoke(
    name: String, arguments: [String: Any], allowWrites: Bool, caller: String? = nil
  ) throws -> Any {
    guard let declaration = table.first(where: { $0.name == name }) else {
      throw ToolError.unknownTool(name)
    }
    // Checked here and not only at list time. `tools/list` is advisory — a
    // client may have cached an older list, or simply call a name it guessed —
    // so the gate has to hold at the point of use as well.
    guard allowWrites || !declaration.mutates else {
      throw ToolError.writesDisabled(name)
    }

    switch name {
    case "list_servers": return listServers()
    case "get_server": return try getServer(arguments)
    case "list_catalog": return listCatalog()
    case "list_profiles": return listProfiles(arguments)
    case "list_workspaces": return listWorkspaces()
    case "list_skills": return listSkills()
    case "list_skill_sources": return listSkillSources()
    case "list_clients": return listClients(arguments)
    case "status": return status()
    case "recent_activity": return recentActivity(arguments, caller: caller)
    case "server_stats": return serverStats(arguments, caller: caller)
    case "check_server_update": return try checkServerUpdate(arguments)

    case "enable_server": return try setEnabled(arguments, to: true)
    case "disable_server": return try setEnabled(arguments, to: false)
    case "install_server": return try installServer(arguments)
    case "update_server": return try updateServer(arguments)
    case "add_custom_server": return try addCustomServer(arguments)
    case "remove_server": return try removeServer(arguments)
    case "upsert_profile": return try upsertProfile(arguments)
    case "remove_profile": return try removeProfile(arguments)
    case "rename_profile": return try renameProfile(arguments)
    case "upsert_workspace": return try upsertWorkspace(arguments)
    case "remove_workspace": return try removeWorkspace(arguments)
    case "update_skill": return try updateSkill(arguments)
    case "upsert_skill_source": return try upsertSkillSource(arguments)
    case "remove_skill_source": return try removeSkillSource(arguments)
    case "set_credential": return try setCredential(arguments)
    case "wire_client": return try wireClient(arguments)
    case "unwire_client": return try unwireClient(arguments)
    case "set_client_lockdown": return try setClientLockdown(arguments)

    default: throw ToolError.unknownTool(name)
    }
  }

  // MARK: - Reading

  private static func listServers() -> Any {
    let profiles = ProfileStore.shared.profiles
    let running = Supervisor.shared.running
    return ServerStore.shared.servers.map { server -> [String: Any] in
      var row: [String: Any] = [
        "id": server.id,
        "display_name": server.displayName,
        "summary": server.summary,
        "origin": describe(server.origin),
        "enabled": server.isEnabled,
        "profiles": profiles.filter { $0.serverID == server.id }.count,
        "running": running.filter { $0.id.hasSuffix("/\(server.id)") }.count,
      ]
      if let waiting = ServerApprovalStore.pending(server.id) {
        row["awaiting_approval"] = ["from": waiting.from]
      }
      if server.origin == .builtin {
        row["installed"] = true
        row["note"] = "runs inside Bastion; nothing to install"
      } else {
        row["installed"] = ServerInstaller.isInstalled(server)
        if let version = ServerInstaller.installedVersion(of: server) {
          row["installed_version"] = version
        }
        // Only the actionable state, and only when a check has actually run.
        // The other four are shapes `get_server` has room to explain and a
        // list row does not, and repeating "unchecked" on every row would be a
        // column that is empty until somebody does something else.
        if case .newer(let latest) = ServerInstaller.shared.availability[server.id] {
          row["update_available"] = latest
        }
        if ServerInstaller.shared.isRunning(server.id) { row["installing"] = true }
        if let failure = ServerInstaller.shared.failures[server.id] { row["last_error"] = failure }
      }
      return row
    }
  }

  private static func getServer(_ arguments: [String: Any]) throws -> Any {
    let id = try string(arguments, "id")
    guard let server = ServerStore.shared.server(id: id) else { throw ToolError.noSuchServer(id) }

    var out: [String: Any] = [
      "id": server.id,
      "display_name": server.displayName,
      "summary": server.summary,
      "origin": describe(server.origin),
      "enabled": server.isEnabled,
      "dialect": server.dialect.rawValue,
      "env": server.env.map {
        [
          "name": $0.name, "required": $0.isRequired, "secret": $0.isSecret,
          "description": $0.summary,
        ]
      },
      "profiles": ProfileStore.shared.profiles.filter { $0.serverID == server.id }.map(\.name),
    ]
    if let waiting = ServerApprovalStore.pending(server.id) {
      out["awaiting_approval"] = [
        "from": waiting.from,
        "note":
          "Arrived from another Mac through iCloud. It runs only once allowed in the Bastion window.",
      ]
    }
    // The transport, said in whatever terms make sense for it. An agent asking
    // about a remote server wants the endpoint and the fact that there is
    // nothing to install; npm fields would be four nulls it has to interpret.
    switch server.transport {
    case .inProcess:
      out["transport"] = "in-process"
      out["note"] = "Bastion itself. Runs in-process, installs nothing, and cannot be removed."
    case .remote(let endpoint):
      out["transport"] = "remote"
      out["url"] = endpoint.absoluteString
      out["note"] =
        "Somebody else runs this one. Bastion relays to it with the profile's credential, "
        + "records every call, and installs nothing. There is no process to supervise."
      if !server.writeTools.isEmpty {
        out["write_tools"] = server.writeTools
        out["write_tools_note"] =
          "Hidden from tools/list while the profile's write gate is off. This filters what "
          + "Bastion forwards; it does not bind the server, so the credential's own scopes "
          + "remain the real boundary."
      }
    case .system(let command):
      out["transport"] = "system"
      out["command"] = command.commandLine
      out["requires"] = command.requires
      out["note"] =
        "Ships with this Mac's developer tools. Bastion runs and supervises it but installs "
        + "nothing, and the tool keeps its own approval, which it gives to Bastion as one agent."
      if !server.writeTools.isEmpty {
        out["write_tools"] = server.writeTools
        out["write_tools_note"] =
          "Hidden from tools/list while the profile's write gate is off. This filters what "
          + "Bastion forwards; anything else that runs the same command reaches every tool."
      }
    case .child(let package):
      out["transport"] = "child"
      out["npm_name"] = package.npmName
      out["bin_name"] = package.binName
      out["published"] = package.distribution == .npm
      out["installed"] = ServerInstaller.isInstalled(server)
      if let version = ServerInstaller.installedVersion(of: server) {
        out["installed_version"] = version
      }
      // What the last check found, and nothing when nothing has asked. Absent
      // rather than "unknown": `availability` is in memory only and a relaunch
      // forgets it, so the honest reading of an empty slot is "no check has
      // been run", which is what a missing key already says.
      if let availability = ServerInstaller.shared.availability[server.id] {
        out["update"] = describe(availability)
      } else if ServerInstaller.shared.isChecking(server.id) {
        out["update"] = ["state": "checking"]
      } else if package.distribution == .npm, ServerInstaller.isInstalled(server) {
        out["update"] = [
          "state": "unchecked",
          "note": "Nothing has asked npm about this server. check_server_update does.",
        ]
      }
    }
    // The third axis of the facade, and the only one an agent cannot work out
    // from `status`: a listing the three declarations would not meaningfully
    // shrink is forwarded whole however the switch is set. Said only when
    // something has been measured and the floor actually holds, so the common
    // case adds no key — and taken from the first measured profile, which is
    // `ServerDetail`'s rule and its reason: a server can vary its tools by
    // auth mode, so there is no single figure to claim.
    if ToolFacade.isOn,
      let measured = ProfileStore.shared.profiles.filter({ $0.serverID == server.id })
        .compactMap({ ToolCostStore.shared.current(for: $0, server: server) }).first,
      !measured.partial,
      let floor = ToolFacade.floor(
        listingBytes: measured.bytes, listingCount: measured.toolCount,
        facadeBytes: ToolFacade.declarationBytes(
          displayName: server.displayName, summary: server.summary, toolCount: measured.toolCount,
          hasWriteDispatcher: (measured.writeToolCount ?? 0) > 0),
        facadeCount: ToolFacade.declarationCount(
          hasWriteDispatcher: (measured.writeToolCount ?? 0) > 0))
    {
      // "Not applied yet", and then the condition. The floor is recomputed
      // from the catalog on every `tools/list`, so the switch is armed here
      // rather than ignored, and an agent told otherwise would go looking for
      // a per-server setting that no longer exists.
      let needed = ToolFacade.toolsWorthFronting(
        hasWriteDispatcher: (measured.writeToolCount ?? 0) > 0)
      out["lazy_tools_note"] =
        "On, but not applied yet: "
        + (floor == .tooFewTools
          ? "\(measured.toolCount) tools is too few to be worth searching, "
          : "the tools that would replace this listing cost about what it costs, ")
        + "so clients are sent the real list. Bastion re-checks on every listing and fronts "
        + (floor == .tooFewTools
          ? "this server from \(needed) tools up."
          : "this server once its listing is worth more than the tools that would replace it.")
    }
    if let gate = server.writeGate { out["write_gate"] = gate }
    if let docs = server.docsURL { out["docs_url"] = docs.absoluteString }
    if !server.stateEnv.isEmpty { out["state_env"] = server.stateEnv }
    if !server.callbackEnv.isEmpty {
      out["callback_env"] = server.callbackEnv.map { ["name": $0.name, "format": $0.format] }
    }
    if !server.authModes.isEmpty {
      // `kind` is reported because `env: []` alone is ambiguous: it reads as a
      // mode with nothing to fill, when it means a mode nothing CAN fill by
      // typing. Without it the answer to "how do I credential this profile"
      // is a blank.
      out["auth_modes"] = server.authModes.map { mode -> [String: Any] in
        var entry: [String: Any] = [
          "id": mode.id, "display_name": mode.displayName, "env": mode.env,
        ]
        switch mode.kind {
        case .env: entry["kind"] = "env"
        case .oauth: entry["kind"] = "oauth"
        case .childOAuth: entry["kind"] = "childOAuth"
        }
        return entry
      }
    }
    return out
  }

  /// Ask npm what it would install, and say where the answer will appear.
  ///
  /// Not awaited, for the same reason `install_server` is not: `npm --dry-run`
  /// against a cold cache is seconds, and a tool call should not hold a
  /// connection open for it. The answer lands in `ServerInstaller.availability`
  /// and `get_server` reports it, which also means a caller that never polls
  /// has still not lost anything — the next `get_server` carries it.
  ///
  /// Declared read-only because it is: `--dry-run` resolves against the
  /// installed tree without writing to it, and nothing about this server
  /// changes. It is the one read tool that reaches the network, and it does so
  /// only because something asked — the same rule the window's own button
  /// follows, and the reason there is no timer behind either of them.
  private static func checkServerUpdate(_ arguments: [String: Any]) throws -> Any {
    let id = try string(arguments, "id")
    guard let server = ServerStore.shared.server(id: id) else { throw ToolError.noSuchServer(id) }
    guard let package = server.package else { throw ToolError.nothingToUpdate(id) }
    guard package.distribution == .npm else {
      throw ToolError.notPublished(id: id, package: package.npmName)
    }
    // `checkForUpdate` requires something to compare against and returns
    // silently without it, which from here would look like a check that ran and
    // found nothing. Said as a refusal instead, naming the tool that fixes it.
    guard let installed = ServerInstaller.installedVersion(of: server) else {
      throw ToolError.notInstalled(id)
    }

    let installer = ServerInstaller.shared
    // Already busy — either answer would be the same one this call would
    // produce, so start nothing and point at the same place.
    guard !installer.isChecking(id), !installer.isRunning(id) else {
      return [
        "id": id, "installed_version": installed, "checking": true,
        "note": installer.isRunning(id)
          ? "'\(id)' is downloading right now, which makes any answer about what npm would "
            + "install stale before it arrives. Poll get_server for 'installed_version'."
          : "A check for '\(id)' is already running. Poll get_server for 'update'.",
      ]
    }

    Task { await installer.checkForUpdate(server) }
    return [
      "id": id, "installed_version": installed, "checking": true,
      "note": "Asking npm what it would install for \(package.npmName). Poll get_server for "
        + "'update'.",
    ]
  }

  /// One `Availability` as an object, for `get_server`.
  ///
  /// A state string plus the number, rather than a sentence alone: a model
  /// deciding whether to call `update_server` needs `pinned-older` to be
  /// machine-readable, because that is the one state where updating is the
  /// wrong move and the version number alone reads like any other.
  private static func describe(_ availability: ServerInstaller.Availability) -> [String: Any] {
    switch availability {
    case .upToDate:
      return ["state": "up-to-date", "note": "npm would change nothing here."]
    case .newer(let latest):
      return [
        "state": "newer", "version": latest,
        "note": "update_server installs \(latest). Anything running from this server is stopped "
          + "when the new code lands.",
      ]
    case .pinnedOlder(let resolved):
      return [
        "state": "pinned-older", "version": resolved,
        "note": "The minimum package age set for this Bastion holds npm at \(resolved), which is "
          + "older than what is installed. update_server would go backwards, not forwards.",
      ]
    case .needsRepair(let count):
      return [
        "state": "needs-repair", "packages": count,
        "note": "The server package itself is current, but \(count) "
          + "\(count == 1 ? "package" : "packages") in its tree "
          + "\(count == 1 ? "is" : "are") missing or out of range. update_server rebuilds it.",
      ]
    case .failed(let reason):
      return ["state": "failed", "error": reason]
    }
  }

  private static func listCatalog() -> Any {
    ServerStore.shared.available.map { server -> [String: Any] in
      var row: [String: Any] = [
        "id": server.id, "display_name": server.displayName, "summary": server.summary,
      ]
      switch server.transport {
      case .child(let package):
        row["transport"] = "child"
        row["npm_name"] = package.npmName
        row["published"] = package.distribution == .npm
        // One bool, and it is the only trust signal in this listing a model can
        // act on: told which of two servers does the same job, it can prefer the
        // one whose bytes are tied to the repository it claims. Emitted for
        // children only — a remote entry installs nothing, so `false` there
        // would read as a mark against it rather than as "not applicable".
        row["provenance"] = package.provenance
      case .remote(let endpoint):
        row["transport"] = "remote"
        row["url"] = endpoint.absoluteString
      case .system(let command):
        row["transport"] = "system"
        row["command"] = command.commandLine
        row["requires"] = command.requires
      case .inProcess:
        row["transport"] = "in-process"
      }
      return row
    }
  }

  /// Profiles, with the one thing this server will never say: a secret's value.
  ///
  /// `secrets_set` reports which secret variables have something in the
  /// Keychain, because "is it configured" is the question worth answering and
  /// it is answered from account names alone — nothing here decrypts, so
  /// listing profiles cannot raise a Keychain prompt.
  ///
  /// One `accounts` query for the whole call, not one per profile and certainly
  /// not one per variable: this used to read every secret of every profile
  /// three times over, which on a dozen items meant dozens of ACL checks for a
  /// question none of them had to answer.
  private static func listProfiles(_ arguments: [String: Any]) -> Any {
    let filter = arguments["server"] as? String
    let accounts = CredentialStore.accounts(.profile)
    return ProfileStore.shared.profiles
      .filter { filter == nil || $0.serverID == filter }
      .map { profile -> [String: Any] in
        var row: [String: Any] = [
          "name": profile.name,
          "server": profile.serverID,
          "endpoint": "/s/\(profile.name)/\(profile.serverID)",
          "allow_writes": profile.allowWrites,
          "values": ServerStore.shared.server(id: profile.serverID)?.shareableValues(
            profile.values) ?? [:],
        ]
        guard let server = ServerStore.shared.server(id: profile.serverID) else { return row }
        let stored = CredentialStore.storedVariables(
          in: accounts, profile: profile.name, server: profile.serverID)
        let secrets = server.env.filter(\.isSecret).map(\.name)
        row["secrets_set"] = secrets.filter { stored.contains($0) }
        row["secrets_unset"] = secrets.filter { !stored.contains($0) }
        let present = ProfileEnvironment.present(for: profile, server: server, stored: stored)
        let missing = ProfileEnvironment.missing(for: profile, server: server, present: present)
        if !missing.isEmpty { row["missing"] = missing }
        return row
      }
  }

  private static func listWorkspaces() -> Any {
    let store = WorkspaceStore.shared
    return store.workspaces.map { workspace -> [String: Any] in
      [
        "name": workspace.name,
        "folders": workspace.folders,
        "resolves_to": store.resolvedKeys(workspace).sorted(),
        "profiles": workspace.profiles,
        "skills": workspace.skills,
        "global_in": workspace.globalIn,
      ]
    }
  }

  private static func upsertWorkspace(_ arguments: [String: Any]) throws -> Any {
    let name = try string(arguments, "name")
    guard let folders = arguments["folders"] as? [String] else {
      throw ToolError.badArgument(name: "folders", expected: "an array of absolute paths")
    }
    guard folders.allSatisfy({ $0.hasPrefix("/") || $0.hasPrefix("~") }) else {
      throw ToolError.badArgument(name: "folders", expected: "absolute paths, or paths under ~")
    }
    guard let profiles = arguments["profiles"] as? [String] else {
      throw ToolError.badArgument(
        name: "profiles", expected: "an array of '<profile>/<server>' ids")
    }
    let known = Set(ProfileStore.shared.profiles.map(\.id))
    let unknown = profiles.filter { !known.contains($0) }
    guard unknown.isEmpty else {
      throw ToolError.badArgument(
        name: "profiles",
        expected: "ids list_profiles shows; not found: \(unknown.joined(separator: ", "))")
    }
    let expanded = folders.map { ($0 as NSString).expandingTildeInPath }
    // Absent keeps what is saved: a caller written before skills existed must
    // not clear them by omission.
    let saved = WorkspaceStore.shared.workspaces.first { $0.name == name }
    var skills = saved?.skills ?? []
    // null is absent, as omitting it is.
    if let given = arguments["skills"], !(given is NSNull) {
      guard let list = given as? [String] else {
        throw ToolError.badArgument(name: "skills", expected: "an array of skill ids")
      }
      // An id already saved here is accepted even when its skill is gone, so
      // a caller can send back the list it read without failing on it.
      let known = Set(SkillStore.shared.catalog.map(\.id)).union(saved?.skills ?? [])
      let unknown = list.filter { !known.contains($0) }
      guard unknown.isEmpty else {
        throw ToolError.badArgument(
          name: "skills",
          expected: "ids list_skills shows; not found: \(unknown.joined(separator: ", "))")
      }
      skills = list
    }
    var globalIn = saved?.globalIn ?? [:]
    if let given = arguments["global_in"], !(given is NSNull) {
      guard let map = given as? [String: [String]] else {
        throw ToolError.badArgument(
          name: "global_in", expected: "an object of profile id → array of client ids")
      }
      let outside = map.keys.filter { !profiles.contains($0) }.sorted()
      guard outside.isEmpty else {
        throw ToolError.badArgument(
          name: "global_in",
          expected: "keys listed in 'profiles'; not there: \(outside.joined(separator: ", "))")
      }
      // A client id already saved here is accepted even when this Mac has no
      // such client: the map syncs from Macs whose clients differ.
      let knownClients = Set(ClientWiring.all.map(\.id))
        .union((saved?.globalIn.values).map { Set($0.joined()) } ?? [])
      let unknown = Set(map.values.joined()).subtracting(knownClients).sorted()
      guard unknown.isEmpty else {
        throw ToolError.badArgument(
          name: "global_in",
          expected: "client ids list_clients shows; not found: \(unknown.joined(separator: ", "))")
      }
      globalIn = map
    }
    try WorkspaceStore.shared.upsert(
      Workspace(
        name: name, folders: expanded, profiles: profiles, skills: skills, globalIn: globalIn))
    let written = WorkspaceStore.shared.workspaces.first { $0.name == name }
    return [
      "name": name,
      "resolves_to": written.map { WorkspaceStore.shared.resolvedKeys($0).sorted() } ?? [],
      "profiles": profiles,
      "skills": skills,
      "global_in": written?.globalIn ?? [:],
      "note":
        "Clients Bastion already configures were rewired. Start a new Claude Code session to "
        + "pick it up.",
    ]
  }

  private static func removeWorkspace(_ arguments: [String: Any]) throws -> Any {
    let name = try string(arguments, "name")
    guard WorkspaceStore.shared.workspaces.contains(where: { $0.name == name }) else {
      throw ToolError.badArgument(name: "name", expected: "a workspace list_workspaces shows")
    }
    try WorkspaceStore.shared.remove(named: name)
    return ["removed": name]
  }

  private static func listSkills() -> Any {
    let store = SkillStore.shared
    let workspaces = WorkspaceStore.shared.workspaces
    let following = Set(store.followingIDs())
    let skills = store.catalog.map { skill -> [String: Any] in
      var row: [String: Any] = [
        "id": skill.id,
        "name": skill.name,
        "source": skill.source,
        "path": skill.path,
        "description_characters": skill.description.count,
        "targets": store.targets(of: skill.id),
        "follows_default": following.contains(skill.id) && !store.overrides(skill.id),
        "workspaces": workspaces.filter { $0.skills.contains(skill.id) }.map(\.name),
      ]
      if let source = store.sources.first(where: { $0.name == skill.source }),
        !source.folders.isEmpty
      {
        row["folders"] = source.folders
      }
      if !skill.problems.isEmpty { row["problems"] = skill.problems }
      if !skill.warnings.isEmpty { row["warnings"] = skill.warnings }
      return row
    }
    let targets = store.targets.map { target -> [String: Any] in
      let report = store.plan.reports[target.id] ?? SkillLinks.TargetReport()
      var row: [String: Any] = [
        "id": target.id, "label": target.label, "path": target.path,
        "description_characters": store.descriptionCharacters(in: target.id),
      ]
      if !target.aliases.isEmpty { row["aliases"] = target.aliases }
      if !report.collisions.isEmpty { row["collisions"] = report.collisions }
      if !report.unavailable.isEmpty { row["unavailable"] = report.unavailable }
      if !report.shadowed.isEmpty { row["shadowed"] = report.shadowed }
      if let refused = report.refused { row["refused"] = refused }
      return row
    }
    let repositories = store.repositoryTargets.map { target -> [String: Any] in
      let report = store.plan.reports[target.id] ?? SkillLinks.TargetReport()
      var row: [String: Any] = ["id": target.id, "label": target.label, "path": target.path]
      if !report.collisions.isEmpty { row["collisions"] = report.collisions }
      if !report.unadopted.isEmpty { row["unadopted"] = report.unadopted.sorted() }
      if !report.unavailable.isEmpty { row["unavailable"] = report.unavailable }
      if !report.shadowed.isEmpty { row["shadowed"] = report.shadowed }
      if let refused = report.refused { row["refused"] = refused }
      let failures = store.failures.filter { $0.target == target.id }
      if !failures.isEmpty { row["failures"] = failures.map(Self.failureRow) }
      return row
    }
    return [
      "default": store.defaultTargets.sorted(), "skills": skills, "targets": targets,
      "repositories": repositories, "linking": SkillStore.reconciles,
    ]
  }

  private static func failureRow(_ failure: SkillLinker.Failure) -> [String: Any] {
    ["target": failure.target, "name": failure.name, "message": failure.message]
  }

  private static func listSkillSources() -> Any {
    let store = SkillStore.shared
    return store.sources.map { source -> [String: Any] in
      var row: [String: Any] = [
        "name": source.name, "path": source.path, "kind": source.kind.rawValue,
        "available": store.available.contains(source.name), "retired": source.retired,
        "skills": store.catalog.filter { $0.source == source.name }.count,
      ]
      if !source.folders.isEmpty { row["folders"] = source.folders }
      return row
    }
  }

  private static func updateSkill(_ arguments: [String: Any]) throws -> Any {
    let store = SkillStore.shared
    // Strict, because a call that loses its id changes the default, which
    // moves every skill: a misspelt or mistyped key is refused, not dropped.
    let allowed: Set<String> = ["id", "targets", "follow_default"]
    if let unknown = arguments.keys.sorted().first(where: { !allowed.contains($0) }) {
      throw ToolError.badArgument(name: unknown, expected: "one of id, targets, follow_default")
    }
    if let given = arguments["id"], !(given is String) {
      throw ToolError.badArgument(name: "id", expected: "a skill id string")
    }
    if let given = arguments["targets"], !(given is [String]) {
      throw ToolError.badArgument(name: "targets", expected: "an array of target ids")
    }
    if let given = arguments["follow_default"], !(given is Bool) {
      throw ToolError.badArgument(name: "follow_default", expected: "a boolean")
    }
    let id = arguments["id"] as? String
    let targets = arguments["targets"] as? [String]
    let reset = arguments["follow_default"] as? Bool == true
    if reset, id == nil || targets != nil {
      throw ToolError.badArgument(
        name: "follow_default", expected: "true with an id and no targets")
    }
    guard targets != nil || reset else {
      throw ToolError.badArgument(
        name: "targets", expected: "an array of target ids, or follow_default with an id")
    }
    var result: [String: Any]
    if let id {
      try store.setTargets(id, reset ? nil : targets.map(Set.init))
      result = [
        "id": id, "targets": store.targets(of: id), "follows_default": !store.overrides(id),
      ]
    } else {
      guard let targets else {
        throw ToolError.badArgument(name: "targets", expected: "an array of target ids")
      }
      try store.setDefault(Set(targets))
      result = ["default": store.defaultTargets.sorted()]
    }
    if !SkillStore.reconciles {
      result["note"] =
        "Linking is off in this build; the change is saved but nothing on disk changed."
    }
    return result
  }

  private static func upsertSkillSource(_ arguments: [String: Any]) throws -> Any {
    let path = (try string(arguments, "path") as NSString).expandingTildeInPath
    guard path.hasPrefix("/") else {
      throw ToolError.badArgument(name: "path", expected: "an absolute path, or a path under ~")
    }
    var folders: [String]?
    if let given = arguments["folders"], !(given is NSNull) {
      guard let list = given as? [String] else {
        throw ToolError.badArgument(name: "folders", expected: "an array of folder paths")
      }
      folders = list
    }
    let store = SkillStore.shared
    let preview: SkillStore.Preview
    do {
      preview = try store.preview(
        adding: path, name: arguments["name"] as? String, folders: folders ?? [])
    } catch SkillStore.StoreError.alreadyASource(let name) {
      guard let folders else {
        return ["name": name, "note": "Already a source; nothing changed."]
      }
      try store.setFolders(name, folders)
      var result: [String: Any] = [
        "name": name, "folders": store.sources.first { $0.name == name }?.folders ?? [],
      ]
      if !store.failures.isEmpty { result["failures"] = store.failures.map(Self.failureRow) }
      if !SkillStore.reconciles {
        result["note"] =
          "Linking is off in this build; the change is saved but nothing on disk changed."
      }
      return result
    }
    try store.commit(preview)
    var result: [String: Any] = [
      "name": preview.source.name,
      "kind": preview.source.kind.rawValue,
      "skills": preview.skills.map(\.id),
      "folders": preview.source.folders,
      "planned": preview.plan.actions.map(\.summary),
      "collisions": preview.plan.reports.filter { !$0.value.collisions.isEmpty }
        .mapValues(\.collisions),
    ]
    if !store.failures.isEmpty { result["failures"] = store.failures.map(Self.failureRow) }
    if !SkillStore.reconciles {
      result["note"] =
        "Linking is off in this build; the change is saved but nothing on disk changed."
    }
    return result
  }

  private static func removeSkillSource(_ arguments: [String: Any]) throws -> Any {
    let name = try string(arguments, "name")
    try SkillStore.shared.removeSource(named: name)
    var result: [String: Any] = ["removed": name]
    if !SkillStore.reconciles {
      result["note"] =
        "Linking is off in this build; the change is saved but nothing on disk changed."
    }
    return result
  }

  /// Profiles no client gets, each with why, so an agent that finds one missing
  /// from a config does not take it for a fault.
  private static func withheldRows(among ids: Set<String>? = nil) -> [[String: Any]] {
    ProfileStore.shared.withheldFromClients
      .filter { ids?.contains($0.key.id) ?? true }
      .sorted { $0.key.id < $1.key.id }
      .map { ["profile": $0.key.id, "reason": $0.value.reason] }
  }

  private static func listClients(_ arguments: [String: Any]) -> Any {
    // The same list `wire_client` writes from, so the status this reports is a
    // status that Configure can actually reach. Reported against every profile,
    // it named a switched-off server as missing and then refused to write it.
    let profiles = ProfileStore.shared.forClients
    // Installed only by default, matching the sidebar: a row about this Mac beats
    // a row describing a config file that does not exist.
    //
    // Named rather than dropped, which is the difference between this and the
    // sidebar. A window can afford to say nothing about an absent client because
    // the person reading it knows what they have installed; an agent does not,
    // and one that cannot see 'cursor' at all will report Bastion as unable to
    // configure Cursor rather than reporting Cursor as absent. The ids stay
    // wirable either way — `wire_client` resolves against `ClientWiring.all`.
    let includeAbsent = arguments["include_not_installed"] as? Bool ?? false
    // Asked once per client. `isInstalled` is a LaunchServices lookup, and the
    // rows and the omitted list both want the answer.
    let all = ClientWiring.all.map { (client: $0, installed: $0.isInstalled) }
    let rows = all.filter { includeAbsent || $0.installed }.map { entry -> [String: Any] in
      let client = entry.client
      var row: [String: Any] = [
        "id": client.id,
        "display_name": client.displayName,
        "config_path": client.configURL.path,
        "installed": entry.installed,
        "status": ClientWiring.status(of: client, profiles: profiles).summary,
        "transport": client.transport == .http ? "http" : "bridge",
        // So a reader knows what it is about to open before it goes looking for
        // JSON and finds TOML.
        "format": client.format == .toml ? "toml" : "json",
        // Whether this client loads a tool's schema when it needs one. A client
        // that does is never fronted with the tool facade, whatever `status`'s
        // lazy_tools says. Its own key rather than folded into `note`, which
        // already carries `client.caveat`.
        "defers_tool_schemas": ToolFacade.clientDefersSchemas(client.id),
      ]
      if let caveat = client.caveat { row["note"] = caveat }
      // Claude Code rows only; nil for every other client.
      if let lockdown = ClientWiring.lockdown(of: client) {
        row["lockdown"] = lockdown.state.summary
      }
      return row
    }

    var out: [String: Any] = ["clients": rows]
    let withheld = withheldRows()
    if !withheld.isEmpty { out["left_out_of_clients"] = withheld }
    let absent = all.filter { !$0.installed }.map(\.client)
    if !includeAbsent, !absent.isEmpty {
      out["not_installed"] = absent.map(\.id)
      out["note"] =
        "Not on this Mac, so not listed: "
        + absent.map(\.displayName).joined(separator: ", ")
        + ". Bastion can still wire any of them; pass include_not_installed for their rows."
    }
    return out
  }

  private static func status() -> Any {
    let entitlement: [String: Any] =
      switch Entitlement.current {
      case .licensed(let license): ["state": "licensed", "email": license.email]
      case .trial: ["state": "trial"]
      case .refused(let reason): ["state": "unlicensed", "reason": reason]
      }

    return [
      "version": AppInfo.version,
      "build": AppInfo.build,
      "debug_build": AppInfo.isDebugBuild,
      "port": Int(Gateway.shared.port),
      "base_url": "http://127.0.0.1:\(Gateway.shared.port)",
      "licence": entitlement,
      "protocol_versions": Dialect.supportedVersions.map(\.rawValue),
      // About forty bytes, and it is how an agent discovers `server_stats`
      // exists and whether enough history stands behind it to be worth asking.
      "stats": statsAvailability(),
      // The one switch, now that there is no per-server answer to report. The
      // other two terms are elsewhere: `defers_tool_schemas` on each
      // `list_clients` row, and `lazy_tools_note` on a `get_server` whose
      // listing is too small to be fronted.
      "lazy_tools": ToolFacade.isOn,
      "running": Activity.shared.instances.map { instance in
        var row: [String: Any] = [
          "id": instance.id, "profile": instance.profile, "server": instance.server,
          "started_at": ISO8601DateFormatter().string(from: instance.startedAt),
          "allow_writes": instance.allowWrites, "calls": instance.calls,
          "restarts": instance.restarts,
          "clients": instance.clients.map { ["id": $0.id, "calls": $0.calls] },
        ]
        // A pid or a host, never a zero standing in for one. An agent reading
        // `"pid": 0` would have to know that means "no process"; a missing key
        // beside `"host"` says it.
        if let pid = instance.pid { row["pid"] = Int(pid) }
        if let host = instance.remoteHost { row["host"] = host }
        return row
      },
    ]
  }

  /// How much of one stored payload a row will echo back.
  ///
  /// `CallCapture.byteCap` (4096) bounds what is STORED, which is the audit
  /// question. This bounds what is REPLAYED to a model, which is a different
  /// one: a caller reading twenty rows does not need four kilobytes of each,
  /// and it already sent those arguments itself.
  private static let payloadEcho = 1024

  /// The ceiling on one `recent_activity` response, before JSON escaping.
  ///
  /// There was none, and the log store's own 4 MB budget does not stand in for
  /// one: that bounds what is KEPT IN MEMORY, while this bounds what is handed
  /// to a model in a single reply. Measured at 96 KB — roughly 24k tokens, more
  /// than this server's entire `tools/list` — for one default call on a profile
  /// recording results.
  private static let activityBudget = 16 * 1024

  /// Roughly what a row costs once serialized, for the budget above. The
  /// constant per key covers the quotes, colon and comma.
  private static func weigh(_ row: [String: Any]) -> Int {
    row.reduce(0) { total, pair in
      total + pair.key.utf8.count + ((pair.value as? String)?.utf8.count ?? 8) + 6
    }
  }

  /// The recent log, scoped to the profile that asked.
  ///
  /// `caller` is the `<profile>/<server>` the request arrived on. Scoping to it
  /// is the important part and it is new: `origin` used to be an optional
  /// *filter*, so an agent on `home/unifi-network` could omit it and read every
  /// line `prod/shopify` had produced. That was harmless while a row was a tool
  /// name and stopped being harmless the moment rows carried arguments.
  ///
  /// Handing back a profile's own payloads is safe by construction — the agent
  /// sent those arguments and received those results, so it learns nothing it
  /// did not already have. Another profile's row never carries them, whatever
  /// the setting says.
  ///
  /// A caller with no profile context reads nothing rather than everything.
  ///
  /// The residual, worth knowing: two clients sharing one profile share one
  /// scope, so one can read the other's calls. Narrowing to per-client is
  /// possible; profile is the boundary everything else in Bastion uses.
  private static func statsAvailability() -> [String: Any] {
    guard CallStats.isEnabled else { return ["enabled": false] }
    let snapshot = CallStats.shared.snapshot(window: .quarter)
    return ["enabled": true, "days": snapshot.daysCovered]
  }

  /// The usage rollup, scoped to the profile that asked.
  ///
  /// **Scoped exactly as `recentActivity` is, and for the same reason.** A stats
  /// tool that reported every profile by default would tell an agent on
  /// `home/unifi-network` that `prod/shopify` did four thousand calls overnight.
  /// That is a smaller leak than arguments and the same kind, so it honours the
  /// same existing opt-in rather than minting a second one — and
  /// `scripts/builtin-check.sh` asserts it the way it asserts the other.
  ///
  /// Never returns a histogram, only p50/p95/max: the buckets are an
  /// implementation detail of how the percentiles are storable, and sixteen
  /// numbers per row would spend the budget on something no caller can read.
  private static func serverStats(_ arguments: [String: Any], caller: String?) -> Any {
    guard CallStats.isEnabled else {
      return ["enabled": false, "note": "Counting is off. Settings › Activity turns it on."]
    }
    let window: CallStats.Window =
      switch arguments["window"] as? String {
      case "today": .today
      case "30d": .month
      case "90d": .quarter
      default: .week
      }
    let top = min(max(arguments["top"] as? Int ?? 5, 1), 20)
    let requested = arguments["server"] as? String
    let widened = CallCapture.reportsAllProfiles
    let callerProfile = caller?.split(separator: "/").first.map(String.init)

    // Narrowed inside the snapshot rather than after it. Filtering the rows
    // afterwards left the totals' timings taken over every profile's calls,
    // so a server this profile never used still came back with somebody
    // else's p50, p95 and max.
    let snapshot = CallStats.shared.snapshot(window: window) { profile, server in
      (widened || profile == callerProfile) && (requested == nil || server == requested)
    }
    let servers = snapshot.servers
    let tools = snapshot.tools

    func timings(_ latency: CallStats.Latency) -> [String: Any] {
      var row: [String: Any] = [:]
      // Absent rather than zero: an unmeasured percentile reported as 0 reads
      // as instantaneous, which is the opposite of what it means.
      if let p50 = latency.p50 { row[latency.p50IsFloor ? "p50_ms_min" : "p50_ms"] = p50 }
      if let p95 = latency.p95 { row[latency.p95IsFloor ? "p95_ms_min" : "p95_ms"] = p95 }
      if let max = latency.max { row["max_ms"] = max }
      return row
    }

    var totals: [String: Any] = [
      "calls": servers.reduce(0) { $0 + $1.calls },
      "failed": servers.reduce(0) { $0 + $1.failures },
      "bytes": servers.reduce(0) { $0 + $1.responseBytes },
      "estimated_tokens": ToolCost.tokens(
        bytes: servers.reduce(0) { $0 + $1.responseBytes }),
    ]
    totals.merge(timings(snapshot.latency)) { current, _ in current }

    var reply: [String: Any] = [
      "window": window.days == 1 ? "today" : "\(window.days)d",
      "days_covered": snapshot.daysCovered,
      "totals": totals,
    ]

    var serverRows: [[String: Any]] = []
    var toolRows: [[String: Any]] = []
    var spent = weigh(totals)
    var omitted = 0

    for row in servers.prefix(top) {
      var out: [String: Any] = [
        "id": row.id, "calls": row.calls, "failed": row.failures,
        "bytes": row.responseBytes, "restarts": row.restarts,
      ]
      out.merge(timings(row.latency)) { current, _ in current }
      let cost = weigh(out)
      guard spent + cost <= activityBudget else {
        omitted += 1
        continue
      }
      spent += cost
      serverRows.append(out)
    }

    for row in tools.prefix(top) {
      var out: [String: Any] = [
        "id": "\(row.profile)/\(row.server)", "tool": row.label, "calls": row.calls,
        "failed": row.failures, "bytes": row.responseBytes,
      ]
      out.merge(timings(row.latency)) { current, _ in current }
      let cost = weigh(out)
      guard spent + cost <= activityBudget else {
        omitted += 1
        continue
      }
      spent += cost
      toolRows.append(out)
    }

    reply["servers"] = serverRows
    reply["tools"] = toolRows
    if omitted > 0 {
      reply["omitted"] = omitted
      reply["note"] =
        "\(omitted) row(s) left out to stay inside a \(activityBudget / 1024) KB reply. "
        + "Ask for a smaller 'top'."
    }
    if snapshot.isPartialWindow {
      reply["partial"] =
        "Only \(snapshot.daysCovered) day(s) of history stand behind this window, so every "
        + "total here is a floor."
    }
    return reply
  }

  private static func recentActivity(_ arguments: [String: Any], caller: String?) -> Any {
    let limit = min(max(arguments["limit"] as? Int ?? 20, 1), 500)
    let requested = arguments["origin"] as? String
    let widened = CallCapture.reportsAllProfiles
    let formatter = ISO8601DateFormatter()

    let matching = LogStore.shared.entries
      .filter { entry in
        // Exactly the caller's own lines, and nothing else.
        //
        // Subsystem lines (`servers`, `profiles`) were let through at first, on
        // the reasoning that they name no profile and carry no payload. They do
        // name one: `[servers] info: saved custom server 'checkscratch'` tells
        // whoever is asking what someone ELSE just configured. builtin-check
        // caught it. An agent that needs Bastion's global state has `status`
        // and `list_servers`, which are gated tools; this one is a window onto
        // your own traffic.
        guard widened || entry.origin == caller else { return false }
        return requested == nil || entry.origin == requested
      }
      .suffix(limit)

    var rows: [[String: Any]] = []
    var spent = 0
    var omitted = 0

    // Filled newest-first so the budget is spent on the recent end — which is
    // what anybody asking for "recent activity" meant — then reversed at the
    // end to restore the documented "newest last".
    for entry in matching.reversed() {
      var row: [String: Any] = [
        "at": formatter.string(from: entry.at), "origin": entry.origin,
        "level": entry.level.rawValue, "text": entry.text,
      ]
      if entry.origin == caller {
        if let arguments = entry.arguments {
          row["arguments"] = CallCapture.truncate(arguments, to: payloadEcho)
        }
        if let result = entry.result {
          row["result"] = CallCapture.truncate(result, to: payloadEcho)
        }
        if entry.failed { row["failed"] = true }
      }

      // One row always comes back. A single oversized entry is still the answer
      // to "what just happened", and an empty list would read as "nothing
      // happened" rather than "too much did".
      let weight = weigh(row)
      if !rows.isEmpty, spent + weight > activityBudget {
        omitted = matching.count - rows.count
        break
      }
      spent += weight
      rows.append(row)
    }

    var out: [String: Any] = ["entries": Array(rows.reversed())]
    // Said rather than silently dropped: a truncated log that does not admit it
    // is a misleading answer to an audit question.
    if omitted > 0 {
      out["omitted"] = omitted
      out["note"] =
        "\(omitted) older entries were left out — this reply reached its "
        + "\(activityBudget / 1024) KB budget. Ask for a smaller limit, or narrow with origin."
    }
    return out
  }

  /// Argument names on Bastion's OWN tools that carry a credential.
  ///
  /// `set_credential`'s whole argument list is exempted from capture by
  /// `CallCapture.neverCapture`, which is the real defence; this is the second
  /// line under it, so a future tool that takes a secret in a differently
  /// named field is still blanked rather than recorded.
  /// `nonisolated` because the audit line is written on the connection's own
  /// thread, not the main actor — `BuiltinServer.handle` reads this twice per
  /// call. An immutable `Set<String>` is `Sendable` and its initialisation is
  /// already once-only, so this states what was always true rather than
  /// changing anything; without it the secrets wall does not compile under the
  /// Swift 6 language mode.
  nonisolated static let secretArgumentNames: Set<String> = [
    "value", "values", "token", "secret",
  ]

  // MARK: - Writing

  private static func setEnabled(_ arguments: [String: Any], to enabled: Bool) throws -> Any {
    let id = try string(arguments, "id")
    guard let server = ServerStore.shared.server(id: id) else { throw ToolError.noSuchServer(id) }
    // Invariant 2. Disabling the control plane through the control plane leaves
    // no way to undo it from here, and an agent that did it by accident would
    // strand the person who asked.
    if !enabled, server.origin == .builtin { throw ToolError.refusedBuiltin("disable") }

    try ServerStore.shared.setEnabled(enabled, for: id)
    return [
      "id": id, "enabled": enabled,
      "note": enabled
        ? "'\(id)' answers again."
        : "'\(id)' is off and any running instance was stopped. Its profiles, their credentials "
          + "and its downloaded code are untouched.",
    ]
  }

  private static func installServer(_ arguments: [String: Any]) throws -> Any {
    let id = try string(arguments, "id")
    try ServerStore.shared.install(catalogEntry: id)
    guard let server = ServerStore.shared.server(id: id) else { throw ToolError.noSuchServer(id) }
    // The download is deliberately not awaited: npm against a cold cache is
    // tens of seconds, which is longer than a tool call should hold a
    // connection open for. The list entry exists either way, which is what
    // makes a failure retryable rather than a dead end.
    // A remote catalog entry has nothing to download, so telling an agent to
    // poll for "installed" would be telling it to wait for an event that never
    // comes. `install_server` still names the step it performed: adding it.
    // A system entry is the same case for the same reason: its code shipped with
    // the Mac, so there is nothing to wait for either.
    if let command = server.command {
      return [
        "id": id, "added": true,
        "note": "'\(id)' is in your list. It runs `\(command.commandLine)`, which ships with "
          + "this Mac's developer tools — nothing is downloaded. It requires \(command.requires) "
          + "It needs a profile before any client can reach it.",
      ]
    }
    guard server.package != nil else {
      return [
        "id": id, "added": true,
        "note": "'\(id)' is in your list. It is a remote server — nothing is downloaded and no "
          + "process is started. It needs a profile before any client can reach it.",
      ]
    }
    // An unpublished entry has nothing to fetch either. Starting the install
    // anyway would fail with "not published to npm yet" and leave the server
    // sitting in `failures`, under a note telling the caller to poll for an
    // "installed" that is never coming. Say it here instead, the way the
    // catalog picker already does.
    guard server.package?.distribution == .npm else {
      return [
        "id": id, "added": true,
        "note": "'\(id)' is in your list, but it is not published to npm — its code cannot be "
          + "downloaded, and it resolves only against a local checkout in a Debug build. It "
          + "needs a profile before any client can reach it.",
      ]
    }
    Task { await ServerInstaller.shared.install(server) }
    return [
      "id": id, "added": true,
      "note": "'\(id)' is in your list and its code is downloading. Poll list_servers for "
        + "'installed'. It needs a profile before any client can reach it.",
    ]
  }

  /// Re-resolve a server's package at `latest` and re-download it.
  ///
  /// The same `ServerInstaller.install` the window's Update button calls, which
  /// is also its Install, its Reinstall and its Repair install — one operation
  /// wearing four labels, because npm resolving `latest` again is all any of
  /// them do. So this tool is the retry for a failed download as well as the
  /// update, and the caller does not have to know which situation it is in.
  private static func updateServer(_ arguments: [String: Any]) throws -> Any {
    let id = try string(arguments, "id")
    guard let server = ServerStore.shared.server(id: id) else { throw ToolError.noSuchServer(id) }
    // Invariant, and the reason this is not simply "reinstall anything": the
    // built-in server is the running app and updates with it, and a remote one
    // is somebody else's process. Neither has a directory to replace.
    guard let package = server.package else { throw ToolError.nothingToUpdate(id) }
    // Refused here rather than left to fail inside the install. `runInstall`
    // would throw `notPublished` on a detached task, which lands in `failures`
    // — visible only to a later `list_servers`, under a note from this tool
    // telling the caller to poll for a version that is never coming.
    guard package.distribution == .npm else {
      throw ToolError.notPublished(id: id, package: package.npmName)
    }

    let installer = ServerInstaller.shared
    let installed = ServerInstaller.installedVersion(of: server)
    guard !installer.isRunning(id) else {
      var busy: [String: Any] = [
        "id": id, "updating": true,
        "note": "'\(id)' is already downloading. Poll list_servers for 'installed_version'.",
      ]
      if let installed { busy["installed_version"] = installed }
      return busy
    }

    Task { await installer.install(server) }
    var out: [String: Any] = ["id": id, "updating": true, "npm_name": package.npmName]
    if let installed { out["installed_version"] = installed }
    // Two different sentences, because the two situations end differently. A
    // server with nothing on disk has no running child to lose and no version
    // to compare against; one that is installed does, and the restart is the
    // part a caller has to be able to warn somebody about before it happens.
    let profiles = ProfileStore.shared.profiles.filter { $0.serverID == id }.count
    out["note"] =
      installed == nil
      ? "'\(id)' had no code on disk and \(package.npmName) is downloading now. Poll "
        + "list_servers for 'installed'."
      : "npm is resolving \(package.npmName)@latest again. Poll list_servers for "
        + "'installed_version' — it may not move, since a re-resolve can change the packages "
        + "underneath an unchanged top-level version. "
        + (profiles == 0
          ? "Nothing is running from this server."
          : "Anything running from "
            + "\(profiles == 1 ? "its profile" : "its \(profiles) profiles") is stopped when the "
            + "new code lands, and starts again on the next request.")
    return out
  }

  private static func addCustomServer(_ arguments: [String: Any]) throws -> Any {
    let id = try string(arguments, "id")
    // A package or an endpoint, never both and never neither. Refused here with
    // the sentence rather than defaulted, because guessing which one was meant
    // is guessing whether to run code on this machine or send a credential off
    // it — the two things this argument chooses between.
    let npmName = arguments["npm_name"] as? String
    let url = arguments["url"] as? String
    switch (npmName?.isEmpty == false, url?.isEmpty == false) {
    case (false, false):
      throw ToolError.badArgument(
        name: "npm_name", expected: "a package name, or a url for a remote server")
    case (true, true):
      throw ToolError.badArgument(
        name: "url", expected: "either npm_name or url, not both — they are different servers")
    default: break
    }
    let isRemote = url?.isEmpty == false

    // A credential is keyed `profile/server/variable`, and the Keychain hands it
    // to whatever `server` points at. So redefining an id that profiles already
    // hold credentials for — or a catalog id, whose profiles may exist or be
    // made later by someone expecting the catalog's server — is reading a
    // secret back by moving where it goes. Refused from here; the window, where
    // a person is looking at what changes, can still do it.
    // Bastion's own id is left to the store, which refuses it by name.
    if id != BuiltinServer.id {
      if ServerCatalog.all.contains(where: { $0.id == id }) { throw ToolError.catalogID(id) }
      let holders = ProfileStore.shared.profileCount(forServer: id)
      guard holders == 0 else {
        throw ToolError.wouldRedirectCredentials(id: id, profiles: holders)
      }
    }

    // Absent and empty are the same answer: nothing to set. Present and the
    // wrong shape is still refused, so a malformed list is not read as none.
    let rawEnv: [[String: Any]]
    switch arguments["env"] {
    case nil: rawEnv = []
    case let list as [[String: Any]]: rawEnv = list
    default: throw ToolError.badArgument(name: "env", expected: "an array of variable objects")
    }
    let oauth = arguments["oauth"] as? Bool ?? false
    if oauth, !isRemote {
      throw ToolError.badArgument(
        name: "oauth", expected: "a url: Bastion can run a sign in only for a remote server")
    }

    let env = try rawEnv.map { entry -> ServerStore.Definition.Variable in
      guard let name = entry["name"] as? String else {
        throw ToolError.badArgument(name: "env[].name", expected: "a string")
      }
      return .init(
        name: name,
        required: entry["required"] as? Bool ?? false,
        secret: entry["secret"] as? Bool ?? false,
        description: entry["description"] as? String ?? "",
        header: (entry["header"] as? [String: Any]).flatMap { raw in
          guard let name = raw["name"] as? String, let format = raw["format"] as? String
          else { return nil }
          return .init(name: name, format: format)
        })
    }

    let definition = ServerStore.Definition(
      displayName: arguments["display_name"] as? String ?? id,
      summary: arguments["summary"] as? String ?? "",
      npmName: isRemote ? nil : npmName,
      // A package is free to put its entry point anywhere, and `ServerInstaller`
      // resolves it from the installed package.json when this is empty. Guessing
      // `<id>-mcp` is a catalog convention, not a fact about somebody else's
      // package.
      binName: isRemote ? nil : (arguments["bin_name"] as? String ?? ""),
      url: url,
      docsUrl: arguments["docs_url"] as? String,
      dialect: arguments["dialect"] as? String ?? BastionServer.Dialect.v2025_11_25.rawValue,
      writeGate: isRemote ? nil : arguments["write_gate"] as? String,
      writeTools: isRemote ? arguments["write_tools"] as? [String] : nil,
      stateEnv: isRemote ? [] : (arguments["state_env"] as? [String] ?? []),
      env: env,
      oauth: oauth ? true : nil)

    try ServerStore.shared.upsert(
      custom: id, definition: definition,
      replacing: ServerStore.shared.contains(id) ? id : nil)

    // Nothing to fetch for a remote server, and `install` would return silently
    // — but the NOTE is the part that matters: telling an agent to poll for
    // "installed" on a server that never installs is telling it to wait forever.
    if !isRemote, let server = ServerStore.shared.server(id: id) {
      Task { await ServerInstaller.shared.install(server) }
    }
    return [
      "id": id, "added": true,
      "note": isRemote
        ? "'\(id)' is in your list and points at \(url ?? ""). Nothing is downloaded and no "
          + "process is started. It needs a profile before any client can reach it"
          + (oauth
            ? ", and that profile needs signing in, which the person does from the Bastion "
              + "window: Sign in, on the profile."
            : ".")
        : "'\(id)' is in your list and \(npmName ?? id) is downloading. It needs a profile "
          + "before any client can reach it.",
    ]
  }

  private static func removeServer(_ arguments: [String: Any]) throws -> Any {
    let id = try string(arguments, "id")
    guard let server = ServerStore.shared.server(id: id) else { throw ToolError.noSuchServer(id) }
    // Invariant 3. `ServerStore.remove` refuses this too; restated so the caller
    // gets the sentence rather than a caught store error.
    guard server.origin != .builtin else { throw ToolError.refusedBuiltin("remove") }

    let profiles = ProfileStore.shared.profiles.filter { $0.serverID == id }.count
    try ServerStore.shared.remove(server)
    return [
      "id": id, "removed": true,
      "note": "'\(id)', \(profiles) profile\(profiles == 1 ? "" : "s"), "
        + "\(profiles == 1 ? "its" : "their") credentials in the Keychain and its downloaded code "
        + "are all gone.",
    ]
  }

  private static func upsertProfile(_ arguments: [String: Any]) throws -> Any {
    // Before anything is written, so a refusal leaves nothing half-done.
    guard arguments["lazy_tools"] == nil else { throw ToolError.retiredLazyTools }
    let name = try string(arguments, "name")
    let serverID = try string(arguments, "server")
    guard Profile.isValidName(name) else {
      throw ToolError.badArgument(
        name: "name",
        expected: "lowercase letters, digits and dashes — it becomes a URL path "
          + "segment and a Keychain account component")
    }
    guard let server = ServerStore.shared.server(id: serverID) else {
      throw ToolError.noSuchServer(serverID)
    }

    let existing = ProfileStore.shared.profile(named: name, server: serverID)
    var values = existing?.values ?? [:]
    var ignored: [String] = []
    if let given = arguments["values"] as? [String: String] {
      let known = Set(server.env.map(\.name))
      let secrets = Set(server.env.filter(\.isSecret).map(\.name))
      for (key, value) in given {
        // A secret handed to this tool would be written to profiles.json in
        // plaintext, which is the exact file this app exists to empty. Refused
        // rather than quietly stored, and named so the caller knows to use
        // set_credential.
        guard !secrets.contains(key) else {
          throw ToolError.badArgument(
            name: "values.\(key)",
            expected: "set with set_credential — '\(key)' is a secret and would otherwise be "
              + "written to disk in plaintext")
        }
        // The write gate is a profile property, not a variable — `allow_writes`
        // below is the only thing that sets it. Refused rather than ignored:
        // an agent that believes it enabled writes and did not will read the
        // profile back, see the variable it just set missing, and try again.
        guard key != server.writeGate else {
          throw ToolError.badArgument(
            name: "values.\(key)",
            expected: "set with the allow_writes flag — '\(key)' is this server's write gate, "
              + "and a value here would be overwritten when the server is started")
        }
        guard known.contains(key) else {
          ignored.append(key)
          continue
        }
        if value.isEmpty { values.removeValue(forKey: key) } else { values[key] = value }
      }
    }

    let profile = Profile(
      name: name, serverID: serverID, values: values,
      allowWrites: arguments["allow_writes"] as? Bool ?? existing?.allowWrites ?? false,
      // Carried over rather than defaulted, like `values` and `allowWrites`
      // above. This tool takes no capture argument, so rebuilding the profile
      // without it would let an agent editing an unrelated field silently
      // reset a choice the person made in the window.
      captureMode: existing?.captureMode)
    try ProfileStore.shared.upsert(profile)

    var out: [String: Any] = [
      "name": name, "server": serverID,
      "created": existing == nil,
      "endpoint": "http://127.0.0.1:\(Gateway.shared.port)/s/\(name)/\(serverID)",
      "allow_writes": profile.allowWrites,
    ]
    let missing = ProfileEnvironment.missing(for: profile, server: server)
    if !missing.isEmpty { out["missing"] = missing }
    if !ignored.isEmpty {
      out["ignored"] = ignored
      out["note"] =
        "'\(serverID)' does not read \(ignored.joined(separator: ", ")), so \(ignored.count == 1 ? "it was" : "they were") dropped."
    }
    return out
  }

  private static func removeProfile(_ arguments: [String: Any]) throws -> Any {
    let name = try string(arguments, "name")
    let serverID = try string(arguments, "server")
    guard let profile = ProfileStore.shared.profile(named: name, server: serverID) else {
      throw ToolError.noSuchProfile(profile: name, server: serverID)
    }
    Supervisor.shared.stop(profile: name, server: serverID)
    try ProfileStore.shared.remove(profile)
    return [
      "name": name, "server": serverID, "removed": true,
      "note": "The profile and every credential it owned in the Keychain are gone. Any client "
        + "still pointing at it will stop working.",
    ]
  }

  private static func renameProfile(_ arguments: [String: Any]) throws -> Any {
    let name = try string(arguments, "name")
    let serverID = try string(arguments, "server")
    let newName = try string(arguments, "new_name")
    guard let profile = ProfileStore.shared.profile(named: name, server: serverID) else {
      throw ToolError.noSuchProfile(profile: name, server: serverID)
    }
    let renamed = try ProfileStore.shared.rename(profile, to: newName)
    return [
      "name": renamed.name, "previous_name": name, "server": serverID,
      "endpoint": "http://127.0.0.1:\(Gateway.shared.port)/s/\(renamed.name)/\(serverID)",
      "note": "Clients Bastion configured now point at the new endpoint. A client configured by "
        + "hand still points at the old one, which no longer answers.",
    ]
  }

  /// Write one secret. There is deliberately no `get_credential`.
  private static func setCredential(_ arguments: [String: Any]) throws -> Any {
    let profileName = try string(arguments, "profile")
    let serverID = try string(arguments, "server")
    let variable = try string(arguments, "variable")
    let value = try string(arguments, "value")

    guard let server = ServerStore.shared.server(id: serverID) else {
      throw ToolError.noSuchServer(serverID)
    }
    guard let profile = ProfileStore.shared.profile(named: profileName, server: serverID) else {
      throw ToolError.noSuchProfile(profile: profileName, server: serverID)
    }
    // Bastion passes a child only the variables its definition lists, so
    // accepting an unknown one would store a credential nothing will ever read
    // — a silent no-op the caller would believe had worked.
    guard server.env.contains(where: { $0.name == variable }) else {
      throw ToolError.unknownVariable(variable: variable, server: serverID)
    }
    // The same no-op one door along. The gate is in `env` and is not a secret,
    // so without this the write succeeds, the Keychain holds the value, and
    // nothing ever reads it: `values(for:)` fetches Keychain entries only for
    // variables the manifest marks secret, and the gate is set from the toggle
    // at spawn either way.
    guard variable != server.writeGate else {
      throw ToolError.badArgument(
        name: "variable",
        expected: "set with upsert_profile's allow_writes flag — '\(variable)' is this "
          + "server's write gate, not a credential")
    }

    let account = CredentialStore.account(
      profile: profileName, server: serverID, variable: variable)
    try CredentialStore.write(.profile, account: account, value: value)
    // The child in memory is holding the old value in its environment; only a
    // restart picks up the new one.
    Supervisor.shared.stop(profile: profileName, server: serverID)

    var out: [String: Any] = [
      "profile": profileName, "server": serverID, "variable": variable, "stored": true,
      "note": "Stored in the Keychain. Any running instance was stopped so the next request "
        + "starts one holding the new value.",
    ]
    let missing = ProfileEnvironment.missing(for: profile, server: server)
    if !missing.isEmpty { out["still_missing"] = missing }
    return out
  }

  private static func wireClient(_ arguments: [String: Any]) throws -> Any {
    let id = try string(arguments, "client")
    guard let client = ClientWiring.all.first(where: { $0.id == id }) else {
      throw ToolError.noSuchClient(id: id, known: ClientWiring.all.map(\.id))
    }

    var profiles = ProfileStore.shared.forClients
    var wantedIDs: Set<String>?
    if let wanted = arguments["profiles"] as? [String] {
      let set = Set(wanted)
      wantedIDs = set
      profiles = profiles.filter { set.contains($0.id) }
      guard !profiles.isEmpty else {
        let withheld = ProfileStore.shared.withheldFromClients
          .filter { set.contains($0.key.id) }
          .map { "\($0.key.id) cannot be wired: \($0.value.reason)" }
          .sorted()
        throw ToolError.badArgument(
          name: "profiles",
          expected: "'<profile>/<server>' ids that exist and that Bastion can serve"
            + (withheld.isEmpty ? "" : ". \(withheld.joined(separator: "; "))"))
      }
    }

    let backup: URL?
    do {
      backup = try ClientWiring.wire(
        client, profiles: profiles, force: arguments["force"] as? Bool ?? false)
    } catch let error as ClientWiring.WireError {
      // Only a collision has an override. `ambiguousKeys` is a prefix the user
      // has to change, and telling an agent to force it would be advice that
      // cannot work.
      guard case .collision = error else { throw error }
      throw ToolError.wireRefused(error.errorDescription ?? "\(error)")
    }

    var out: [String: Any] = [
      "client": id, "wired": profiles.map(\.id),
      "config_path": client.configURL.path,
    ]
    if let backup { out["backup"] = backup.path }
    let withheld = withheldRows(among: wantedIDs)
    if !withheld.isEmpty { out["left_out"] = withheld }
    out["note"] =
      "The config carries a revocable loopback token, never a credential. "
      + (client.transport == .bridge
        ? "This client spawns bastion-bridge, which starts Bastion on demand."
        : "This client reaches Bastion over HTTP, so Bastion has to be running.")
    return out
  }

  private static func unwireClient(_ arguments: [String: Any]) throws -> Any {
    let id = try string(arguments, "client")
    guard let client = ClientWiring.all.first(where: { $0.id == id }) else {
      throw ToolError.noSuchClient(id: id, known: ClientWiring.all.map(\.id))
    }
    let backup = try ClientWiring.unwire(client)
    var out: [String: Any] = ["client": id, "unwired": true]
    if let backup { out["backup"] = backup.path }
    out["note"] =
      "Only Bastion's own entries were removed; everything else in the file is as it was."
    return out
  }

  private static func setClientLockdown(_ arguments: [String: Any]) throws -> Any {
    let id = try string(arguments, "client")
    guard let client = ClientWiring.all.first(where: { $0.id == id }) else {
      throw ToolError.noSuchClient(id: id, known: ClientWiring.all.map(\.id))
    }
    guard ClientWiring.supportsLockdown(client) else {
      throw ToolError.badArgument(
        name: "client", expected: "a Claude Code client id: 'claude-code' or 'claude-code@<name>'")
    }
    guard let on = arguments["on"] as? Bool else { throw ToolError.missingArgument("on") }
    let backup: URL?
    do {
      backup = try ClientWiring.setLockdown(
        client, on: on, force: arguments["force"] as? Bool ?? false)
    } catch let refusal as ClientLockdown.Refusal {
      throw ToolError.lockdownRefused(refusal.localizedDescription)
    }
    let lockdown = ClientWiring.lockdown(of: client)
    var out: [String: Any] = [
      "client": id,
      "state": lockdown?.state.summary ?? "unknown",
      "settings_path": ClientWiring.settingsURL(for: client)?.path ?? "",
    ]
    if let backup { out["backup"] = backup.path }
    if let plan = lockdown?.plan {
      out["allowed"] = plan.kept
      out["skipped"] = plan.skipped
    }
    out["note"] = "Start a new Claude Code session to apply. deniedMcpServers is never touched."
    return out
  }

  // MARK: - Arguments

  private static func string(_ arguments: [String: Any], _ key: String) throws -> String {
    guard let value = arguments[key] as? String, !value.isEmpty else {
      throw ToolError.missingArgument(key)
    }
    return value
  }

  private static func describe(_ origin: BastionServer.Origin) -> String {
    switch origin {
    case .catalog: "catalog"
    case .custom: "custom"
    case .builtin: "built-in"
    }
  }
}

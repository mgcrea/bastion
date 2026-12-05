import Foundation
import SupportKitSettings

/// What changed, in the build you are running.
///
/// Generated from the repository's `CHANGELOG.md` by `make changelog`, the same
/// way `ServerCatalog` is generated from `servers.json` and for the same reason:
/// a copy nobody regenerates is a copy that rots, and here it would rot into the
/// worst possible shape — release notes that confidently describe a different
/// build.
///
/// **Why generated rather than bundled.** The obvious alternative is to ship
/// `CHANGELOG.md` as a resource and parse it at launch. Bastion's app target has
/// an empty resources build phase — everything in `Contents/Resources` is put
/// there by the Makefile's `bundle` target — so a bundled markdown file would be
/// present in a `make bundle` build and absent from a plain Xcode one. Baking
/// the text in at generation time also means the parse happens once, in Node,
/// where `changelog-check` can assert the result, rather than on every launch
/// where nothing can.
///
/// Only the data lives here. The types, the seen/unseen bookkeeping, the
/// markdown rendering and the pane are `SupportKitSettings`' `ReleaseNotes` and
/// `WhatsNewSettingsPane`, shared with Armada, Cupertino and Cadence; the
/// typealiases let the generated literals keep their short names. Every string
/// below is **raw markdown**, which `ReleaseNotes.markdown(_:_:)` renders.
///
/// The list is capped — see `SHOWN` in `scripts/generate-changelog.mjs`
/// — because this is the pane you open after updating, not an archive. The full
/// history is a link away, and `CHANGELOG.md` remains the source of truth.
nonisolated enum Changelog {
  typealias Release = ChangelogRelease
  typealias Section = ChangelogRelease.Section
  typealias Entry = ChangelogRelease.Entry

  /// The releases, the installed version and the seen key, in one value the
  /// badge, the indicators and the pane all read.
  ///
  /// The seen key stays `changelogSeenVersion`, the package's default and the
  /// key Bastion has always written, so nobody's read releases come back unread.
  ///
  /// Suppressed under a screenshot capture: whether an indicator appears would
  /// otherwise depend on what the capturing Mac last read, which is drift with no
  /// code change behind it, and `DemoSeed`'s header forbids a capture writing
  /// the seen version back into the user's real preference domain.
  static let notes = ReleaseNotes(
    releases: releases,
    unreleased: unreleased,
    showsUnreleased: AppInfo.isDebugBuild,
    isSuppressed: { DemoSeed.isEnabled })

  /// Whether to draw an indicator anywhere. False under a capture, through
  /// `notes`' suppression.
  static var hasUnseen: Bool { notes.badge > 0 }

  /// Where the full history lives, since only the most recent releases are here.
  static let historyURL = URL(string: "https://github.com/mgcrea/bastion/blob/main/CHANGELOG.md")!

  // MARK: - Generated

  // <generated:changelog> generated from CHANGELOG.md by `make changelog` — do not edit by hand

  /// The most recent 5 releases, newest first.
  ///
  /// Split into one `let` per release rather than a single nested literal.
  /// Swift's expression type-checker is superlinear in the depth of an array
  /// literal, and this one is releases of sections of entries of strings — the
  /// exact shape that turns into a multi-second type-check with no diagnostic.
  // swift-format-ignore
  static let releases: [Release] = [v1_45_0, v1_44_0, v1_43_0, v1_42_0, v1_41_0]

  // swift-format-ignore
  private static let v1_45_0: Release = Release(
    version: "1.45.0",
    date: "2026-12-05",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Skill sources scoped to folders.",
            body: [
              "A skill source can be limited to a set of folders. Its skills are linked into the repositories those folders resolve to, and into no global skills folder. A release runbook for one app no longer needs a workspace made just to hold it. Choose the folders from the source's menu in Settings › Skills, or pass `folders` to `upsert_skill_source`.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Grok Build and Antigravity skills folders.",
            body: [
              "Skills can be switched on for `~/.grok/skills` and `~/.gemini/config/skills` when those apps are installed. When Bastion first sees one of these folders, a skill already linked there stays switched on for it.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Name a skill source.",
            body: [
              "`upsert_skill_source` takes a `name`, so a source whose folder is called `skills` no longer has to be listed as `skills-2`.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 3,
            headline: "Synced settings a Mac learns after an update.",
            body: [
              "A setting written by a newer Bastion on another Mac is now applied once this Mac updates, instead of waiting for the next change to it.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_44_0: Release = Release(
    version: "1.44.0",
    date: "2026-12-02",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Saved catalogs for local Mac apps.",
            body: [
              "Bastion saves each profile’s tool, resource, and prompt lists after the app answers. Clients can connect, browse the saved lists, and search for tools while the app is closed. Bastion keeps the copy on this Mac and refreshes it when the app answers again.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 1,
            headline: "Open the app when a client needs it.",
            body: [
              "A tool call, resource read, or prompt request opens the app in the background. Describing a tool can start the app early so the call waits less. The app still opens on the first connection if Bastion needs a fresh copy, such as after the app updates.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_43_0: Release = Release(
    version: "1.43.0",
    date: "2026-12-02",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Open the app when a client connects.",
            body: [
              "A server at a loopback address such as `127.0.0.1` now offers this on its card. When nothing answers there, Bastion opens the app you chose in the background, waits up to 20 seconds for its server, then sends the request. Clients that list tools when a session starts, Claude Code among them, open it then. The choice is kept on this Mac only and is never synced.",
            ]),
          Entry(
            ordinal: 1,
            headline: "The add-server sheet offers the same checkbox.",
            body: [
              "It is unticked, and suggests the app that sent the link.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 2,
            headline: "Clearer errors when nothing answers at a loopback address.",
            body: [
              "Bastion says the app is probably not open, or that it was opened and its MCP server never answered.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_42_0: Release = Release(
    version: "1.42.0",
    date: "2026-11-30",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Grok Build trusts a folder when Bastion writes its project file.",
            body: [
              "A session then reads that file without a separate trust step. A folder already marked untrusted is left that way, and the grant is removed when the project file goes.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_41_0: Release = Release(
    version: "1.41.0",
    date: "2026-11-29",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Workspace profiles reach Codex, Grok Build and Antigravity CLI.",
            body: [
              "Bastion sets up project configuration for these clients alongside Claude Code. It keeps tokens outside the repository, excludes its own config files from Git, and leaves existing project configuration alone.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Choose where a workspace profile is also global.",
            body: [
              "Use the globe menu next to a profile to make it available in every folder for selected clients, including Claude Desktop.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Grok Build has its own client setup.",
            body: [
              "Bastion writes Grok's configuration directly. The bridge also accepts `--token-file` for clients that use it to connect from a project.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 3,
            headline: "OAuth refusals are visible in the browser.",
            body: [
              "The callback page tells you when sign-in was refused.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Sync preserves held records and encryption keys.",
            body: [
              "An older version can no longer delete a held record, and a first push stops if the local encryption key cannot be read.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Custom servers validate their write gate.",
            body: [
              "Bastion rejects a gate that names a variable the server definition does not declare.",
            ]),
        ]),
      Section(
        name: "Security",
        lead: [],
        entries: [
          Entry(
            ordinal: 6,
            headline: "A client config holding Bastion's token is never readable by another user, even for a moment.",
            body: [
              "Writing a client's config used to stage the new file at the default mode and set 0600 only after swapping it in, and a swap hands the new file the old one's mode: a 0644 `mcp.json` held the new token at 0644 from the swap until the chmod after it. The staged file is now created 0600, and an existing config is made 0600 before the swap. From swift-mcp-kit 1.11.0, which took this from Cupertino.",
            ]),
          Entry(
            ordinal: 7,
            headline: "OAuth checks the destinations it contacts.",
            body: [
              "Token, registration and revocation endpoints follow the same internal-address rules as discovery.",
            ]),
        ]),
    ])

  /// Work that is written down but not shipped.
  ///
  /// `nil` in any tagged build: CI asserts the CHANGELOG's head section is the
  /// tag's version, so there is no `[Unreleased]` left to emit by then. The
  /// pane shows it in debug builds only, where it is true of what is running.
  static let unreleased: Release? = nil
  // </generated:changelog>
}

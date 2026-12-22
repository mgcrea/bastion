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
  static let releases: [Release] = [v1_47_0, v1_46_1, v1_46_0, v1_45_0, v1_44_0]

  // swift-format-ignore
  private static let v1_47_0: Release = Release(
    version: "1.47.0",
    date: "2026-12-22",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Help › Check for Updates….",
            body: [
              "The Help menu checks for a new Bastion at once, as Settings › Updates › Check Now does.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 1,
            headline: "Codex, Antigravity CLI and Grok Build get the real tool list.",
            body: [
              "All three now load a tool's schema on demand by themselves, so Bastion no longer puts its own search tools in front of theirs. For an older version that does not, set Fetches tool schemas itself to No in the client's settings.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Built with Xcode 27 and the macOS 27 SDK.",
            body: [
              "Bastion still runs on macOS 26 and later.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Updates come through Sparkle 2.11.0",
            body: [
              ", up from 2.10.1.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 4,
            headline: "Load tools on demand names the right tool for a write.",
            body: [
              "Search results and tool descriptions told the model to run everything through `bastion_call_tool`, which refuses writes, so a first write often failed and had to be retried. Descriptions now name `bastion_call_write_tool` for a write, and search results mark each one.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Reloading a connector picks up a remote server's new tools.",
            body: [
              "With Load tools on demand, Bastion kept the tool list it had fetched from a server reached by URL for the whole session, so a tool added since could not be found by search. A reload now fetches the list again.",
            ]),
          Entry(
            ordinal: 6,
            headline: "A long error in the sidebar wraps normally.",
            body: [
              "When the window worked out its minimum size, a long workspace or gateway error could wrap one character per line.",
            ]),
        ]),
      Section(
        name: "Security",
        lead: [],
        entries: [
          Entry(
            ordinal: 7,
            headline: "The embedded Node runtime is 24.24.0",
            body: [
              ", up from 24.22.3, for Node's December 2026 security release. It carries npm 11.21.3.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_46_1: Release = Release(
    version: "1.46.1",
    date: "2026-12-05",
    sections: [
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Description warnings, in one place.",
            body: [
              "A description over the Agent Skills standard's 1,024 characters loads fine in Claude Code and Grok Build, and only a stricter client reading `~/.agents/skills` may skip it. Settings › Skills no longer marks every such skill with an icon whose explanation never appeared; the Shared section lists them once, with their lengths.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_46_0: Release = Release(
    version: "1.46.0",
    date: "2026-12-05",
    sections: [
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "One set of skills folders for every skill.",
            body: [
              "Settings › Skills now opens with a single row, \"Link skills into\", and every skill follows it, so each agent you tick sees the same skills. A skill can still have folders of its own, or be switched off, from its row's menu, where it shows a tag naming them. Your current choices carry over unchanged: the folders most skills were in become the default, and the rest keep theirs. Description warnings now sit behind an icon instead of a line on every row. `update_skill` sets the default when given no skill id, and `follow_default` returns a skill to it.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 1,
            headline: "Skill source order across Macs.",
            body: [
              "The order of skill sources, which decides which of two same-named skills wins, is now kept when another Mac receives them for the first time. It could come back in alphabetical order.",
            ]),
        ]),
    ])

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

  /// Work that is written down but not shipped.
  ///
  /// `nil` in any tagged build: CI asserts the CHANGELOG's head section is the
  /// tag's version, so there is no `[Unreleased]` left to emit by then. The
  /// pane shows it in debug builds only, where it is true of what is running.
  // swift-format-ignore
  private static let unreleasedRelease: Release = Release(
    version: "Unreleased",
    date: "",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Search your servers.",
            body: [
              "A search field at the top of the main window's sidebar filters the server list as you type, by server name or profile. ⌘F puts the cursor in it.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 1,
            headline: "Clients only get servers they can use.",
            body: [
              "A server that is switched off, or a profile that is not signed in or is missing a credential, no longer stays in your clients' configs to fail at the start of every session. Its entry returns by itself when you switch the server on or sign in.",
            ]),
        ]),
    ])

  // swift-format-ignore
  static let unreleased: Release? = unreleasedRelease
  // </generated:changelog>
}

import Foundation

/// Which credentials exist, by account name, for deciding what goes in a
/// client's config.
///
/// Names only: asking for values would meet a per-item Keychain ACL for every
/// profile. Held between reads, because the Clients pane and every sidebar dot
/// ask on each redraw, and dropped the moment `CredentialStore` adds or deletes
/// an item.
enum CredentialPresence {
  struct Snapshot {
    let variables: [String]
    let authorized: Set<String>
  }

  private static var cached: (generation: Int, snapshot: Snapshot)?
  /// The last refusal. A locked keychain can answer with a dialog, and one
  /// redraw asks once per client, so it is given a moment before the next try.
  private static var refused: (generation: Int, at: Date)?

  /// Nil when the answer cannot be trusted, which callers must not read as
  /// "nothing is set". See `ClientEligibility.withheld`.
  static var current: Snapshot? {
    // A capture reads no keychain, so every fixture would look signed out.
    if DemoSeed.isEnabled { return nil }
    #if !DEBUG
      // A Release build signed without the keychain entitlement cannot see
      // credentials the installed app has moved, and shares its client configs.
      guard CredentialStore.usesDataProtection else { return nil }
    #endif
    let generation = CredentialStore.presenceGeneration
    if let cached, cached.generation == generation { return cached.snapshot }
    if let refused, refused.generation == generation,
      Date().timeIntervalSince(refused.at) < 5
    {
      return nil
    }
    do {
      let snapshot = Snapshot(
        variables: try CredentialStore.knownAccounts(.profile),
        authorized: Set(try CredentialStore.knownAccounts(.oauth)))
      cached = (generation, snapshot)
      refused = nil
      return snapshot
    } catch {
      refused = (generation, Date())
      hostLog(
        "wiring", .error,
        "could not list credentials, so no profile is left out for missing one: "
          + error.localizedDescription)
      return nil
    }
  }

  /// `ProfileEnvironment.missing`, without decrypting anything.
  static func missing(for profile: Profile, server: BastionServer, in current: Snapshot)
    -> [String]
  {
    let stored = CredentialStore.storedVariables(
      in: current.variables, profile: profile.name, server: server.id)
    return ProfileEnvironment.missing(
      for: profile, server: server,
      present: ProfileEnvironment.present(for: profile, server: server, stored: stored),
      isAuthorized: current.authorized.contains(
        CredentialStore.oauthAccount(profile: profile.name, server: server.id)))
  }

  /// Keep client configs in step with sign-ins, sign-outs and secrets, whoever
  /// makes them. Called once at launch, before the gateway can serve a request.
  static func startFollowing() {
    CredentialStore.onPresenceChange {
      Task { @MainActor in ClientWiring.scheduleRewire() }
    }
  }
}

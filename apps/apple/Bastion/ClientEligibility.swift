import Foundation

/// Which profiles belong in a client's config, and why one does not.
///
/// An entry for a server Bastion will refuse is not harmless. Every session of
/// every wired client connects to it at startup, fails, and carries the failure
/// into its context. So a profile is written only while a request under it
/// could be answered, and comes back by itself when that changes.
///
/// Foundation only, so `make wiring-check` can hold it to that.
nonisolated enum ClientEligibility {
  enum Withheld: Equatable {
    /// The server is switched off in Bastion.
    case serverOff
    /// Nothing to authenticate with. Carries `ProfileEnvironment.missing`.
    case needsCredentials([String])

    /// For a badge.
    var label: String {
      switch self {
      case .serverOff: "server off"
      case .needsCredentials: "needs credentials"
      }
    }

    /// For a tool's reply, where the reader cannot open a pane to find out.
    var reason: String {
      switch self {
      case .serverOff: "its server is switched off in Bastion"
      case .needsCredentials(let missing): "it is missing \(missing.joined(separator: ", "))"
      }
    }
  }

  /// Why a profile stays out of client configs, or nil when it belongs there.
  ///
  /// `missing` is nil when the Keychain could not be asked. That is not the
  /// same as empty-handed: a locked keychain read as "signed out" would take
  /// every working entry out of every client. Unknown withholds nothing.
  static func withheld(isEnabled: Bool, missing: [String]?) -> Withheld? {
    guard isEnabled else { return .serverOff }
    guard let missing, !missing.isEmpty else { return nil }
    return .needsCredentials(missing)
  }

  /// Whether a client Bastion has just written has to be remembered as wired,
  /// or nil to leave that as it was.
  ///
  /// `isWired` reads the config, so a client left with no entry of ours would
  /// never be written again, and switching its one server back on would do
  /// nothing. Only an entry really in the file ends that. Nothing written and
  /// nothing withheld is not proof: a sign-in can land halfway through a pass,
  /// and a project folder can be on a volume that is not mounted.
  static func remembers(entriesWritten: Int, withheld: Int) -> Bool? {
    if entriesWritten > 0 { return false }
    return withheld > 0 ? true : nil
  }
}

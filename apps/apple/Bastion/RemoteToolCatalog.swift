/// Shared by clients that see the full list and clients that search it through Bastion.
nonisolated struct RemoteToolCatalog: Sendable {
  private var tools: SendableJSON<[[String: Any]]>?

  /// A connector reload asks for tools/list again, even when the upstream session survives.
  func cached(for method: String) -> SendableJSON<[[String: Any]]>? {
    method == "tools/list" ? nil : tools
  }

  /// A single page cannot replace the catalog used by other clients.
  mutating func record(method: String, params: [String: Any]?, result: [String: Any]) {
    guard method == "tools/list", params?["cursor"] == nil, result["nextCursor"] == nil,
      let list = result["tools"] as? [[String: Any]]
    else { return }
    tools = SendableJSON(list)
  }
}

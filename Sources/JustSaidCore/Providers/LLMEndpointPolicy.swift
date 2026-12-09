import Foundation
import Network

enum LLMEndpointPolicy {
  case openAICompatible
  case httpsOnly

  init(providerID: String) {
    self = providerID == AnthropicMessagesContract.providerID ? .httpsOnly : .openAICompatible
  }

  func allows(_ url: URL) -> Bool {
    guard let address = URLComponents(url: url, resolvingAgainstBaseURL: true),
      let parsedHost = address.host, !parsedHost.isEmpty
    else { return false }

    var host = parsedHost.lowercased()
    if host.hasPrefix("["), host.hasSuffix("]") {
      host = String(host.dropFirst().dropLast())
      guard IPv6Address(host) != nil else { return false }
    } else {
      let disallowed = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        .union(CharacterSet(charactersIn: "%:/?#@\\[]"))
      guard host.rangeOfCharacter(from: disallowed) == nil else { return false }
    }

    switch address.scheme?.lowercased() {
    case "https": return true
    case "http" where self == .openAICompatible:
      guard address.percentEncodedUser == nil, address.percentEncodedPassword == nil else {
        return false
      }
      return host == "localhost" || host == "127.0.0.1" || host == "::1"
    default: return false
    }
  }

  var rejectionMessage: String {
    switch self {
    case .openAICompatible: return "地址需要 HTTPS，仅本机网关支持 HTTP。"
    case .httpsOnly: return "地址需要 HTTPS。"
    }
  }
}

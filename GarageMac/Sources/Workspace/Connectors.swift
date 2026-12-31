import Foundation
import Security

enum Provider: String, Codable {
  case github, devin, custom
  var symbol: String {
    switch self {
    case .github: return "chevron.left.forwardslash.chevron.right"
    case .devin: return "cloud.fill"
    case .custom: return "puzzlepiece.extension.fill"
    }
  }
}

struct Connector: Codable, Identifiable, Equatable {
  var id: String
  var kind: Provider
  var name: String
  var endpoint = ""
  var organization = ""
  var hasKey = false
  var shareWithService = false

  static let github = Connector(id: "github", kind: .github, name: "GitHub")
  static let devin = Connector(id: "devin", kind: .devin, name: "Devin")
  static func custom() -> Connector {
    Connector(id: UUID().uuidString, kind: .custom, name: "")
  }
  var account: String { kind == .custom ? "custom." + id : kind.rawValue }
  func validated() throws -> Connector {
    var copy = self
    copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    copy.organization = organization.trimmingCharacters(in: .whitespacesAndNewlines)
    copy.endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !copy.name.isEmpty, copy.name.count <= 60, !copy.name.contains(where: \.isNewline) else {
      throw SettingsError("Enter a name of up to 60 characters.")
    }
    if kind == .custom {
      guard UUID(uuidString: id) != nil, let url = URLComponents(string: copy.endpoint),
        url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty, url.url != nil,
        url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
        !copy.endpoint.contains("\\"), !copy.endpoint.contains(where: \.isWhitespace)
      else {
        throw SettingsError(
          "Enter a full HTTPS address without credentials, query parameters or fragments.")
      }
      copy.organization = ""
      copy.shareWithService = false
    } else {
      guard id == kind.rawValue else { throw SettingsError("Invalid connector identity.") }
      copy.endpoint = ""
      if kind == .devin {
        guard
          copy.organization.range(of: "^[a-zA-Z0-9_-]{1,128}$", options: .regularExpression) != nil
        else { throw SettingsError("Enter your Devin organization ID.") }
      } else {
        copy.organization = ""
      }
    }
    return copy
  }
}

struct SettingsError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

protocol CredentialVault {
  func get(_ account: String) throws -> String
  func put(_ token: String, for account: String) throws
  func remove(_ account: String) throws
}

struct LoginKeychain: CredentialVault {
  private func lookup(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: AppIdentity.keychain,
      kSecAttrAccount as String: account,
      kSecAttrSynchronizable as String: false,
    ]
  }
  private func check(_ code: OSStatus) throws {
    guard code == errSecSuccess else {
      if code == errSecItemNotFound {
        throw SettingsError("This key is missing. Save it again in Settings.")
      }
      throw SettingsError(
        "Keychain access failed (\(code)). Check the login keychain and try again.")
    }
  }
  func get(_ account: String) throws -> String {
    var query = lookup(account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    try check(SecItemCopyMatching(query as CFDictionary, &result))
    guard let data = result as? Data, let value = String(data: data, encoding: .utf8),
      !value.isEmpty
    else {
      throw SettingsError("The saved key could not be read.")
    }
    return value
  }
  func put(_ token: String, for account: String) throws {
    var query = lookup(account)
    let value = [kSecValueData as String: Data(token.utf8)]
    let code = SecItemUpdate(query as CFDictionary, value as CFDictionary)
    if code == errSecItemNotFound {
      query[kSecAttrLabel as String] = AppIdentity.name + " · " + account
      query.merge(value) { _, new in new }
      try check(SecItemAdd(query as CFDictionary, nil))
    } else {
      try check(code)
    }
  }
  func remove(_ account: String) throws {
    let code = SecItemDelete(lookup(account) as CFDictionary)
    if code != errSecItemNotFound { try check(code) }
  }
}

struct ConnectorCatalog: Codable {
  var entries: [Connector] = [.github, .devin]
  var preferred: Harness = .codex
  var defaultFolder = ""

  func entry(_ id: String) -> Connector? { entries.first { $0.id == id } }
  static func read(_ directory: URL) throws -> Self {
    let file = directory.appendingPathComponent("Connectors.json")
    guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
    let saved = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    guard Set(saved.entries.map(\.id)).count == saved.entries.count,
      saved.entry("github")?.kind == .github, saved.entry("devin")?.kind == .devin
    else {
      throw SettingsError("Invalid connector settings.")
    }
    for e in saved.entries where e.hasKey || e.kind == .custom {
      guard try e.validated() == e else { throw SettingsError("Invalid connector settings.") }
    }
    return saved
  }
  func save(_ directory: URL) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let file = directory.appendingPathComponent("Connectors.json")
    try JSONEncoder().encode(self).write(to: file, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }

  mutating func update(
    _ input: Connector, secret: String, remove: Bool = false, directory: URL,
    vault: any CredentialVault
  ) throws {
    let prior = entry(input.id)
    var next = self
    var value = remove ? input : try input.validated()
    let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    let erase = remove && prior?.hasKey == true
    if remove {
      if value.kind == .custom {
        next.entries.removeAll { $0.id == value.id }
      } else {
        value = value.kind == .github ? .github : .devin
      }
    } else {
      if prior?.hasKey == true && value.endpoint != prior?.endpoint && key.isEmpty {
        throw SettingsError("Re-enter the key to authorize the new endpoint.")
      }
      guard key.utf8.count <= 4096 && key.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else {
        throw SettingsError("Keys must be a single line without spaces.")
      }
      value.hasKey = !key.isEmpty || prior?.hasKey == true
      guard value.hasKey || value.kind == .custom else {
        throw SettingsError("Enter a key to connect.")
      }
    }
    if !remove || value.kind != .custom {
      if let i = next.entries.firstIndex(where: { $0.id == value.id }) {
        next.entries[i] = value
      } else {
        next.entries.append(value)
      }
    }
    let change = erase || (!remove && !key.isEmpty)
    let original = change && prior?.hasKey == true ? try? vault.get(value.account) : nil
    if erase {
      try vault.remove(value.account)
    } else if change {
      try vault.put(key, for: value.account)
    }
    do { try next.save(directory) } catch {
      if change {
        if let original {
          try vault.put(original, for: value.account)
        } else if prior?.hasKey != true {
          try vault.remove(value.account)
        }
      }
      throw error
    }
    self = next
  }
}

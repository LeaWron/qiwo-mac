import Foundation
import Security

struct QiwoWebDavSettings: Codable {
  var serverUrl: String = ""
  var remotePath: String = "qiwo-rime-sync"
  var username: String = ""
  var deviceId: String = ""
  var autoSync: Bool = false
  var syncIntervalMinutes: Int = 60

  static let defaultRemotePath = "qiwo-rime-sync"

  var resolvedDeviceId: String {
    let trimmed = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty {
      return trimmed
    }
    return Self.defaultDeviceId
  }

  private static let defaultDeviceId = ProcessInfo.processInfo.hostName
  private static let lock = NSLock()
  private static var cached: (date: Date, size: Int, settings: Self)?

  static func settingsFile() -> URL {
    QiwoApp.userDir.appendingPathComponent(".qiwo-sync/webdav.plist")
  }

  static func load() -> Self {
    lock.lock()
    defer { lock.unlock() }
    let file = settingsFile()
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
          let date = attrs[.modificationDate] as? Date, let size = attrs[.size] as? Int else {
      cached = nil
      return Self()
    }
    if let cached, date == cached.date, size == cached.size { return cached.settings }
    guard let data = try? Data(contentsOf: file) else { return Self() }
    var settings = (try? PropertyListDecoder().decode(Self.self, from: data)) ?? Self()
    if settings.remotePath.isEmpty { settings.remotePath = defaultRemotePath }
    settings.syncIntervalMinutes = max(1, settings.syncIntervalMinutes)
    cached = (date, size, settings)
    return settings
  }

  func save() -> Bool {
    let file = Self.settingsFile()
    let dir = file.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    guard let data = try? PropertyListEncoder().encode(self) else { return false }
    do {
      try data.write(to: file, options: .atomic)
      return true
    } catch {
      return false
    }
  }

  func buildRemoteUrl() -> String {
    var server = serverUrl.trimmingCharacters(in: .whitespaces)
    var remote = remotePath.trimmingCharacters(in: .whitespaces)

    if server.isEmpty { return "" }
    if remote.isEmpty { return server }

    if remote.hasPrefix("http://") || remote.hasPrefix("https://") {
      return remote
    }

    while server.hasSuffix("/") || server.hasSuffix("\\") {
      server.removeLast()
    }
    while remote.hasPrefix("/") || remote.hasPrefix("\\") {
      remote.removeFirst()
    }

    if remote.isEmpty { return server }
    return "\(server)/\(remote)"
  }
}

// MARK: - Keychain password storage

enum QiwoKeychain {
  private static let service = "im.rime.inputmethod.Qiwo.webdav"
  private static let account = "webdav-password"

  static func loadPassword() -> String {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess,
          let data = item as? Data,
          let password = String(data: data, encoding: .utf8)
    else { return "" }
    return password
  }

  static func savePassword(_ password: String) {
    if password.isEmpty {
      deletePassword()
      return
    }
    guard let data = password.data(using: .utf8) else { return }

    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account
    ]

    if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
      let update: [String: Any] = [kSecValueData as String: data]
      SecItemUpdate(query as CFDictionary, update as CFDictionary)
    } else {
      var add = query
      add[kSecValueData as String] = data
      SecItemAdd(add as CFDictionary, nil)
    }
  }

  static func deletePassword() {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account
    ]
    SecItemDelete(query as CFDictionary)
  }
}

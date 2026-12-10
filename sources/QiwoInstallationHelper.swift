import Foundation

/// 确保 Rime 的 installation.yaml 包含正确的同步配置。
/// installation_id 使用设备标识，sync_dir 指向 "sync/"。
enum QiwoInstallationHelper {
  static let syncDir = "sync"

  /// 确保 installation.yaml 包含正确的 installation_id 和 sync_dir。
  /// 如果 installation_id 被替换，会迁移旧的 sync 数据到新目录。
  static func ensure(rimeUserDir: String, deviceId: String) {
    let file = URL(fileURLWithPath: rimeUserDir).appendingPathComponent("installation.yaml")
    let safeId = makeSafeId(deviceId)
    let syncDirPath = syncDirForYaml(rimeUserDir: rimeUserDir)
    var oldInstallationId: String?

    if FileManager.default.fileExists(atPath: file.path) {
      guard var content = try? String(contentsOf: file, encoding: .utf8) else { return }

      // 提取旧的 installation_id
      if let match = try? NSRegularExpression(pattern: #"(?m)^installation_id:\s*(?:"([^"]*)"|([^\r\n]*))"#)
        .firstMatch(in: content, range: NSRange(content.startIndex..., in: content)),
        let range = Range(match.range(at: match.range(at: 1).location != NSNotFound ? 1 : 2), in: content) {
        oldInstallationId = String(content[range]).trimmingCharacters(in: .whitespacesAndNewlines)
      }

      // 替换或添加 installation_id
      if content.contains("installation_id:") {
        content = content.replacingOccurrences(
          of: #"(?m)^installation_id:\s*(?:"[^"]*"|[^\r\n]*)"#,
          with: "installation_id: \"\(safeId)\"",
          options: .regularExpression
        )
      } else {
        content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        content.append("\ninstallation_id: \"\(safeId)\"\n")
      }

      if content.contains("sync_dir:") {
        content = content.replacingOccurrences(
          of: #"(?m)^sync_dir:\s*(?:"[^"]*"|[^\r\n]*)"#,
          with: "sync_dir: \"\(syncDirPath)\"",
          options: .regularExpression
        )
      } else {
        content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        content.append("\nsync_dir: \"\(syncDirPath)\"\n")
      }

      try? content.write(to: file, atomically: true, encoding: .utf8)

      // 迁移旧的 sync 数据
      if let oldId = oldInstallationId, oldId != safeId {
        migrateSyncData(rimeUserDir: rimeUserDir, from: oldId, to: safeId)
      }
      return
    }

    // 新建
    let yaml = """
      distribution: "Qiwo"
      distribution_version: "1.0"
      installation_id: "\(safeId)"
      sync_dir: "\(syncDirPath)"
      """
    try? yaml.write(to: file, atomically: true, encoding: .utf8)
  }

  /// 将旧 installation_id 的 sync 数据迁移到新目录。
  private static func migrateSyncData(rimeUserDir: String, from oldId: String, to newId: String) {
    let syncDirUrl = URL(fileURLWithPath: rimeUserDir).appendingPathComponent(syncDir)
    let oldDir = syncDirUrl.appendingPathComponent(oldId)
    let newDir = syncDirUrl.appendingPathComponent(newId)

    guard FileManager.default.fileExists(atPath: oldDir.path) else { return }

    try? FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)

    if let files = try? FileManager.default.contentsOfDirectory(at: oldDir, includingPropertiesForKeys: nil) {
      for file in files {
        let dest = newDir.appendingPathComponent(file.lastPathComponent)
        try? FileManager.default.moveItem(at: file, to: dest)
      }
    }

    // 删除旧的空目录
    try? FileManager.default.removeItem(at: oldDir)
  }

  /// 确保 sync/{device_id}/ 目录存在。
  static func ensureSyncExportDir(rimeUserDir: String, deviceId: String) {
    let dir = URL(fileURLWithPath: rimeUserDir)
      .appendingPathComponent(syncDir)
      .appendingPathComponent(makeSafeId(deviceId))
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  /// Normalises a configured device id into one that is safe everywhere it lands.
  ///
  /// The id becomes a directory name under `sync/`, a segment of the WebDAV
  /// path, and the value of `installation_id` inside a double-quoted YAML
  /// scalar. The previous rule blacklisted four characters and let a quote
  /// through, producing `installation_id: "my"device"` — invalid YAML that stops
  /// Rime deploying, with nothing pointing at the cause.
  ///
  /// Mirrors `installation::safe_device_id` in qiwo-sync-core,
  /// `QiwoSync.safeDeviceId` in qiwo-android and the sanitiser in qiwo-ibus's
  /// `rime_main.c`; pinned by `device_id_cases.jsonl`. Change them together.
  private static func makeSafeId(_ deviceId: String) -> String {
    var out = ""
    for character in deviceId.lowercased() {
      let mapped: Character
      if character.isASCII &&
          (character.isLetter || character.isNumber ||
           character == "." || character == "_" || character == "-") {
        mapped = character
      } else {
        mapped = "-"
      }
      // Collapse runs of the replacement character.
      if mapped == "-" && out.last == "-" {
        continue
      }
      out.append(mapped)
    }

    let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return trimmed.isEmpty ? "unknown" : trimmed
  }

  private static func syncDirForYaml(rimeUserDir: String) -> String {
    URL(fileURLWithPath: rimeUserDir)
      .appendingPathComponent(syncDir)
      .path
      .replacingOccurrences(of: "\\", with: "/")
  }
}

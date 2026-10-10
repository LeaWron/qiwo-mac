import Foundation

final class QiwoWebDavSync {
  enum Mode: String {
    case sync
    case push
    case pull
    case syncUserDict = "sync-user-dict"
    case cleanupResiduals = "cleanup-residuals"
  }

  private let settings: QiwoWebDavSettings
  private let password: String

  init(settings: QiwoWebDavSettings, password: String) {
    self.settings = settings
    self.password = password
  }

  func run(mode: Mode = .sync, requestId: String? = nil, nativeTaskId: String? = nil) -> (success: Bool, exitCode: Int32, output: String) {
    guard let syncTool = findSyncTool() else {
      return (false, -1, "qiwo-rime-sync not found in app bundle. Expected at Resources/qiwo-sync/qiwo-rime-sync")
    }

    let url = settings.buildRemoteUrl()
    if url.isEmpty {
      return (false, -1, "WebDAV server URL is not configured.")
    }

    let userDir = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Rime").path

    var args: [String] = [
      mode.rawValue,
      "--frontend", "squirrel",
      "--rime-user-dir", userDir,
      "--remote-url", url
    ]

    if !settings.username.isEmpty {
      args.append(contentsOf: ["--username", settings.username])
    }

    args.append(contentsOf: ["--device-id", settings.resolvedDeviceId])

    if let requestId { args.append(contentsOf: ["--request-id", requestId]) }

    var env = ProcessInfo.processInfo.environment
    if let nativeTaskId { env["QIWO_NATIVE_TASK_ID"] = nativeTaskId }
    if !password.isEmpty {
      env["QIWO_WEBDAV_PASSWORD"] = password
      args.append(contentsOf: ["--password-env", "QIWO_WEBDAV_PASSWORD"])
    }

    let process = Process()
    process.executableURL = syncTool
    process.arguments = args
    process.environment = env

    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe

    do {
      try process.run()
      if let nativeTaskId {
        DispatchQueue.global(qos: .utility).async {
          while process.isRunning {
            if Self.cancelled(nativeTaskId) { process.terminate(); return }
            Thread.sleep(forTimeInterval: 0.1)
          }
        }
      }
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      let output = String(data: data, encoding: .utf8) ?? ""

      return (process.terminationStatus == 0, process.terminationStatus, output)
    } catch {
      return (false, -1, error.localizedDescription)
    }
  }

  static func cleanupSupported() -> Bool {
    let sync = QiwoWebDavSync(settings: QiwoWebDavSettings.load(), password: "")
    guard let tool = sync.findSyncTool() else { return false }
    let process = Process()
    process.executableURL = tool
    process.arguments = ["cleanup-capability"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      process.waitUntilExit()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      return process.terminationStatus == 0 && String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "qiwo-cleanup-v2"
    } catch { return false }
  }

  static func cancelled(_ id: String) -> Bool {
    FileManager.default.fileExists(atPath: QiwoApp.userDir.appendingPathComponent(".qiwo-sync/native-cancel/\(id)").path)
  }

  static func control(_ arguments: [String]) -> (ok: Bool, code: Int32, output: String) {
    let sync = QiwoWebDavSync(settings: QiwoWebDavSettings.load(), password: "")
    guard let tool = sync.findSyncTool() else { return (false, -1, "") }
    let process = Process(); process.executableURL = tool
    process.arguments = arguments + ["--rime-user-dir", QiwoApp.userDir.path]
    let pipe = Pipe(); process.standardOutput = pipe;process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return (process.terminationStatus == 0, process.terminationStatus,
        String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    } catch { return (false, -1, "") }
  }

  static func syncApplySupported() -> Bool {
    let sync = QiwoWebDavSync(settings: QiwoWebDavSettings.load(), password: "")
    guard let tool = sync.findSyncTool() else { return false }
    let process = Process();process.executableURL = tool;process.arguments = ["sync-apply-capability"]
    let pipe = Pipe();process.standardOutput = pipe;process.standardError = FileHandle.nullDevice
    do {
      try process.run();let data = pipe.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit()
      return process.terminationStatus == 0 && String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "qiwo-sync-apply-v1"
    } catch { return false }
  }

  private func findSyncTool() -> URL? {
    if let executable = Bundle.main.executableURL {
      let tool = executable.deletingLastPathComponent().appendingPathComponent("qiwo-sync/qiwo-rime-sync")
      if FileManager.default.isExecutableFile(atPath: tool.path) { return tool }
    }

    // 1. App bundle Resources/qiwo-sync/
    if let resourcePath = Bundle.main.resourcePath {
      let bundled = URL(fileURLWithPath: resourcePath)
        .appendingPathComponent("qiwo-sync/qiwo-rime-sync")
      if FileManager.default.isExecutableFile(atPath: bundled.path) {
        return bundled
      }
    }

    // 2. System path (installed by install.sh)
    let systemPath = URL(fileURLWithPath: "/usr/local/bin/qiwo-rime-sync")
    if FileManager.default.isExecutableFile(atPath: systemPath.path) {
      return systemPath
    }

    return nil
  }
}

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
    guard let syncTool = Self.syncTool else {
      return (false, -1, "qiwo-rime-sync not found in app bundle. Expected at Resources/qiwo-sync/qiwo-rime-sync")
    }

    let url = settings.buildRemoteUrl()
    if url.isEmpty {
      return (false, -1, "WebDAV server URL is not configured.")
    }

    let userDir = QiwoApp.userDir.path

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
      let reader = pipe.fileHandleForReading
      var data = Data()
      if let nativeTaskId {
        var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var sentTermination = false
        while true {
          if !sentTermination, Self.cancelled(nativeTaskId), process.isRunning {
            process.terminate()
            sentTermination = true
          }
          let ready = poll(&descriptor, 1, 100)
          if ready < 0 {
            if errno == EINTR { continue }
            reader.closeFile()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            return (false, -1, "无法读取同步进程输出")
          }
          if ready > 0 {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
          }
        }
      } else {
        data = reader.readDataToEndOfFile()
      }
      process.waitUntilExit()
      let output = String(data: data, encoding: .utf8) ?? ""

      return (process.terminationStatus == 0, process.terminationStatus, output)
    } catch {
      return (false, -1, error.localizedDescription)
    }
  }

  static func cleanupSupported() -> Bool {
    guard let tool = syncTool else { return false }
    let process = Process()
    process.executableURL = tool
    process.arguments = ["cleanup-capability"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return process.terminationStatus == 0 && String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "qiwo-cleanup-v2"
    } catch { return false }
  }

  static func cancelled(_ id: String) -> Bool {
    FileManager.default.fileExists(atPath: QiwoApp.userDir.appendingPathComponent(".qiwo-sync/native-cancel/\(id)").path)
  }

  static func control(_ arguments: [String]) -> (ok: Bool, code: Int32, output: String) {
    guard let tool = syncTool else { return (false, -1, "") }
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
    guard let tool = syncTool else { return false }
    let process = Process();process.executableURL = tool;process.arguments = ["sync-apply-capability"]
    let pipe = Pipe();process.standardOutput = pipe;process.standardError = FileHandle.nullDevice
    do {
      try process.run();let data = pipe.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit()
      return process.terminationStatus == 0 && String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "qiwo-sync-apply-v1"
    } catch { return false }
  }

  private static let syncTool = findSyncTool()

  private static func findSyncTool() -> URL? {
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

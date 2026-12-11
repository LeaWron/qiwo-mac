//
//  Main.swift
//  Qiwo
//
//  Created by Leo Liu on 5/10/24.
//

import Foundation
import InputMethodKit
import AppKit

@main
struct QiwoApp {
  static let userDir = if let pwuid = getpwuid(getuid()) {
    URL(fileURLWithFileSystemRepresentation: pwuid.pointee.pw_dir, isDirectory: true, relativeTo: nil).appending(components: "Library", "Rime")
  } else {
    try! FileManager.default.url(for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: false).appendingPathComponent("Rime", isDirectory: true)
  }
  static let appDir = "/Library/Input Methods/Qiwo.app".withCString { dir in
    URL(fileURLWithFileSystemRepresentation: dir, isDirectory: false, relativeTo: nil)
  }
  static let logDir = FileManager.default.temporaryDirectory.appending(component: "rime.qiwo", directoryHint: .isDirectory)

  // swiftlint:disable:next cyclomatic_complexity
  static func main() {
    let rimeAPI: RimeApi_stdbool = rime_get_api_stdbool().pointee

    let handled = autoreleasepool {
      let installer = QiwoInstaller()
      let args = CommandLine.arguments
      if args.count > 1 {
        switch args[1] {
        case "--sync-apply-capability":
          guard QiwoWebDavSync.syncApplySupported() else { exit(1) }
          let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
          guard others.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) else { exit(1) }
          print("qiwo-sync-apply-v1")
          return true
        case "--safe-sync", "--merge-pending", "--safe-deploy":
          let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
          guard others.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) else { exit(1) }
          let id = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
          let action = args[1] == "--safe-deploy" ? "deploy" : args[1] == "--merge-pending" ? "merge" : "sync"
          DistributedNotificationCenter.default().postNotificationName(.init("QiwoSafeSyncNotification"), object: nil,
            userInfo: ["requestId": id, "action": action], deliverImmediately: true)
          let folder = userDir.appendingPathComponent(".qiwo-sync/native-requests")
          let accepted = folder.appendingPathComponent("\(id).accepted.json")
          let reply = folder.appendingPathComponent("\(id).result.json")
          let acceptanceDeadline = Date().addingTimeInterval(10)
          let deadline = ProcessInfo.processInfo.systemUptime + 30 * 60
          while ProcessInfo.processInfo.systemUptime < deadline {
            if let data = try? Data(contentsOf: reply), data.count < 65536,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ok = object["ok"] as? Bool {
              try? FileManager.default.removeItem(at: accepted)
              try? FileManager.default.removeItem(at: reply)
              exit(ok ? 0 : 1)
            }
            if !FileManager.default.fileExists(atPath: accepted.path) && Date() > acceptanceDeadline { exit(1) }
            if !NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
                .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) { exit(1) }
            Thread.sleep(forTimeInterval: 0.1)
          }
          exit(1)
        case "--cleanup-capability":
          guard QiwoWebDavSync.cleanupSupported() else { exit(1) }
          print("qiwo-cleanup-v2")
          return true
        case "--cleanup":
          guard args.count == 3, args[2].range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { exit(3) }
          let id = args[2]
          let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
          guard others.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) else { exit(1) }
          DistributedNotificationCenter.default().postNotificationName(.init("QiwoCleanupNotification"), object: nil,
            userInfo: ["requestId": id], deliverImmediately: true)
          let reply = userDir.appendingPathComponent(".qiwo-sync/managed-requests/\(id).result.json")
          let deadline = Date().addingTimeInterval(195)
          while Date() < deadline {
            if let data = try? Data(contentsOf: reply),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ok = object["ok"] as? Bool { exit(ok ? 0 : 1) }
            Thread.sleep(forTimeInterval: 0.1)
          }
          exit(1)
        case "--quit":
          let bundleId = Bundle.main.bundleIdentifier!
          let runningQiwos = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
          runningQiwos.forEach { $0.terminate() }
          return true
        case "--check-updates":
          let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
          guard others.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) else { exit(1) }
          DistributedNotificationCenter.default().postNotificationName(.init("QiwoCheckUpdatesNotification"), object: nil, userInfo: nil, deliverImmediately: true)
          return true
        case "--reload":
          DistributedNotificationCenter.default().postNotificationName(.init("QiwoReloadNotification"), object: nil)
          return true
        case "--register-input-source", "--install":
          installer.register()
          return true
        case "--enable-input-source":
          if args.count > 2 {
            let modes = args[2...].map { QiwoInstaller.InputMode(rawValue: $0) }.compactMap { $0 }
            if !modes.isEmpty {
              installer.enable(modes: modes)
              return true
            }
          }
          installer.enable()
          return true
        case "--disable-input-source":
          if args.count > 2 {
            let modes = args[2...].map { QiwoInstaller.InputMode(rawValue: $0) }.compactMap { $0 }
            if !modes.isEmpty {
              installer.disable(modes: modes)
              return true
            }
          }
          installer.disable()
          return true
        case "--select-input-source":
          if args.count > 2, let mode = QiwoInstaller.InputMode(rawValue: args[2]) {
            installer.select(mode: mode)
          } else {
            installer.select()
          }
          return true
        case "--build":
          // Notification
          QiwoApplicationDelegate.showMessage(msgText: NSLocalizedString("deploy_update", comment: ""))
          // Build all schemas in current directory
          var builderTraits = RimeTraits.rimeStructInit()
          builderTraits.setCString("rime.qiwo-builder", to: \.app_name)
          rimeAPI.setup(&builderTraits)
          rimeAPI.deployer_initialize(nil)
          _ = rimeAPI.deploy()
          return true
        case "--sync":
          DistributedNotificationCenter.default().postNotificationName(.init("QiwoSyncNotification"), object: nil)
          return true
        case "--webdav-sync":
          DistributedNotificationCenter.default().postNotificationName(.init("QiwoWebDavSyncNotification"), object: nil)
          return true
        case "--webdav-sync-settings":
          if residentIsRunning {
            DistributedNotificationCenter.default().postNotificationName(.init("QiwoSettingsNotification"),
              object: nil, userInfo: nil, deliverImmediately: true)
          } else {
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            let controller = QiwoSyncSettingsController()
            guard let window = controller.window else { exit(1) }
            let token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
              object: window, queue: .main) { _ in app.stopModal() }
            controller.showWindow(nil)
            app.activate(ignoringOtherApps: true)
            withExtendedLifetime(controller) { _ = app.runModal(for: window) }
            NotificationCenter.default.removeObserver(token)
          }
          return true
        case "--help":
          print(helpDoc)
          return true
        default:
          break
        }
      }
      return false
    }
    if handled {
      return
    }

    autoreleasepool {
      // find the bundle identifier and then initialize the input method server
      let main = Bundle.main
      let connectionName = main.object(forInfoDictionaryKey: "InputMethodConnectionName") as! String
      _ = IMKServer(name: connectionName, bundleIdentifier: main.bundleIdentifier!)
      // load the bundle explicitly because in this case the input method is a
      // background only application
      let app = NSApplication.shared
      let delegate = QiwoApplicationDelegate()
      app.delegate = delegate
      app.setActivationPolicy(.accessory)

      // opencc will be configured with relative dictionary paths
      FileManager.default.changeCurrentDirectoryPath(main.sharedSupportPath!)

      if NSApp.qiwoAppDelegate.problematicLaunchDetected() {
        print("Problematic launch detected!")
        let args = ["Problematic launch detected! Qiwo may be suffering a crash due to improper configuration. Revert previous modifications to see if the problem recurs."]
        let task = Process()
        task.executableURL = "/usr/bin/say".withCString { dir in
          URL(fileURLWithFileSystemRepresentation: dir, isDirectory: false, relativeTo: nil)
        }
        task.arguments = args
        try? task.run()
      } else {
        NSApp.qiwoAppDelegate.setupRime()
        NSApp.qiwoAppDelegate.startRime(fullCheck: false)
        NSApp.qiwoAppDelegate.loadSettings()
        print("Qiwo reporting!")
      }

      // finally run everything
      app.run()
      print("Qiwo is quitting...")
      rimeAPI.finalize()
    }
    return
  }

  static var residentIsRunning: Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!).contains {
      $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && $0.activationPolicy == .accessory
    }
  }

  static let helpDoc = """
Supported arguments:
Perform actions:
  --quit                     quit all Qiwo process
  --check-updates            open the Sparkle update window
  --reload                   deploy
  --sync                     sync user data
  --webdav-sync              sync user data via WebDAV
  --webdav-sync-settings     open WebDAV sync settings
  --build                    build all schemas in current directory
Install Qiwo:
  --install, --register-input-source    register input source
  --enable-input-source [source id...]  input source list optional
  --disable-input-source [source id...] input source list optional
  --select-input-source [source id]     input source optional
"""
}

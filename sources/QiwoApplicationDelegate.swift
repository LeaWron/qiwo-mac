//
//  QiwoApplicationDelegate.swift
//  Qiwo
//
//  Created by Leo Liu on 5/6/24.
//

import UserNotifications
import Sparkle
import AppKit

final class QiwoApplicationDelegate: NSObject, NSApplicationDelegate, SPUStandardUserDriverDelegate, UNUserNotificationCenterDelegate {
  static let rimeWikiURL = URL(string: "https://github.com/rime/home/wiki")!
  static let updateNotificationIdentifier = "QiwoUpdateNotification"
  static let notificationIdentifier = "QiwoNotification"

  let rimeAPI: RimeApi_stdbool = rime_get_api_stdbool().pointee
  var config: QiwoConfig?
  var panel: QiwoPanel?
  var enableNotifications = false
  let updateController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
  var supportsGentleScheduledUpdateReminders: Bool {
    true
  }

  func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
    NSApp.setActivationPolicy(.regular)
    if !state.userInitiated {
      NSApp.dockTile.badgeLabel = "1"
      let content = UNMutableNotificationContent()
      content.title = NSLocalizedString("A new update is available", comment: "Update")
      content.body = NSLocalizedString("Version [version] is now available", comment: "Update").replacingOccurrences(of: "[version]", with: update.displayVersionString)
      let request = UNNotificationRequest(identifier: Self.updateNotificationIdentifier, content: content, trigger: nil)
      UNUserNotificationCenter.current().add(request)
    }
  }

  func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
    NSApp.dockTile.badgeLabel = ""
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.updateNotificationIdentifier])
  }

  func standardUserDriverWillFinishUpdateSession() {
    NSApp.setActivationPolicy(.accessory)
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
    if response.notification.request.identifier == Self.updateNotificationIdentifier && response.actionIdentifier == UNNotificationDefaultActionIdentifier {
      updateController.updater.checkForUpdates()
    }

    completionHandler()
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    panel = QiwoPanel(position: .zero)
    addObservers()
    startAutoSync()
  }

  func applicationWillTerminate(_ notification: Notification) {
    // swiftlint:disable:next notification_center_detachment
    NotificationCenter.default.removeObserver(self)
    DistributedNotificationCenter.default().removeObserver(self)
    panel?.hide()
  }

  func deploy() {
    guard nativeTaskGate.try() else { return }
    defer { nativeTaskGate.unlock() }

    print("Start maintenance...")
    self.shutdownRime()
    self.startRime(fullCheck: true)
    self.loadSettings()
  }

  func syncUserData() {
    guard nativeTaskGate.try() else { return }
    defer { nativeTaskGate.unlock() }

    print("Sync user data")
    _ = rimeAPI.sync_user_data()
  }

  // MARK: - WebDAV sync

  typealias WebDavSyncCompletion = (_ success: Bool, _ message: String) -> Void

  private var webdavSettingsController: QiwoSyncSettingsController?
  private var autoSyncTimer: Timer?
  private let nativeTaskGate = NSRecursiveLock()

  func qiwoWebDavSync() {
    let settings = QiwoWebDavSettings.load()
    let password = QiwoKeychain.loadPassword()
    runWebDavSync(settings: settings, password: password, notify: true)
  }

  func qiwoWebDavSync(
    settings: QiwoWebDavSettings,
    password: String,
    completion: @escaping WebDavSyncCompletion
  ) {
    runWebDavSync(settings: settings, password: password, notify: false, completion: completion)
  }

  private func runWebDavSync(
    settings: QiwoWebDavSettings,
    password: String,
    notify: Bool,
    completion: WebDavSyncCompletion? = nil
  ) {
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      guard nativeTaskGate.try() else {
        completion?(false, "另一项同步、部署或清理任务正在进行")
        return
      }
      defer { nativeTaskGate.unlock() }
      guard !rimeAPI.is_maintenance_mode() else {
        completion?(false, "输入法正在维护，请稍后重试")
        return
      }

      if notify {
        QiwoApplicationDelegate.showMessage(msgText:
          NSLocalizedString("WebDAV sync starting...", comment: ""))
      }

      // 1. 确保 installation.yaml 配置了 sync_dir 和 installation_id
      let deviceId = settings.resolvedDeviceId
      QiwoInstallationHelper.ensure(
        rimeUserDir: QiwoApp.userDir.path,
        deviceId: deviceId
      )
      QiwoInstallationHelper.ensureSyncExportDir(
        rimeUserDir: QiwoApp.userDir.path,
        deviceId: deviceId
      )

      // 2. 先导出用户词库
      _ = self.rimeAPI.sync_user_data()

      // 3. WebDAV 同步（配置 + 用户词库）
      let sync = QiwoWebDavSync(settings: settings, password: password)
      let result = sync.run(mode: .sync)

      let message: String
      if result.success {
        // 4. 导入合并用户词库
        _ = self.rimeAPI.sync_user_data()

        // 5. 重新部署
        self.deploy()

        message = NSLocalizedString("WebDAV sync completed.", comment: "")
      } else {
        message = result.output.isEmpty
          ? "WebDAV sync failed (exit code \(result.exitCode))."
          : result.output
      }

      if notify {
        QiwoApplicationDelegate.showMessage(msgText: message)
      }
      completion?(result.success, message)
    }
  }

  func startAutoSync() {
    let settings = QiwoWebDavSettings.load()
    guard settings.autoSync, settings.syncIntervalMinutes > 0 else {
      stopAutoSync()
      return
    }

    let interval = TimeInterval(settings.syncIntervalMinutes * 60)
    autoSyncTimer?.invalidate()
    autoSyncTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
      self?.performAutoSync()
    }
    // 立即执行一次
    performAutoSync()
  }

  func stopAutoSync() {
    autoSyncTimer?.invalidate()
    autoSyncTimer = nil
  }

  private func performAutoSync() {
    let settings = QiwoWebDavSettings.load()
    runWebDavSync(settings: settings, password: QiwoKeychain.loadPassword(), notify: false)
  }

  private func cleanupRequested(_ notification: Notification) {
    guard let id = notification.userInfo?["requestId"] as? String,
          id.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { return }
    let reply = QiwoApp.userDir.appendingPathComponent(".qiwo-sync/managed-requests/\(id).result.json")
    func failure(_ message: String) {
      let object: [String: Any] = ["ok": false, "message": message]
      if let data = try? JSONSerialization.data(withJSONObject: object) {
        try? data.write(to: reply, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: reply.path)
      }
    }
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      guard nativeTaskGate.try() else { failure("另一项同步、部署或清理任务正在进行"); return }
      defer { nativeTaskGate.unlock() }
      guard !rimeAPI.is_maintenance_mode() else { failure("输入法正在维护，请稍后重试"); return }
      let sync = QiwoWebDavSync(settings: QiwoWebDavSettings.load(), password: QiwoKeychain.loadPassword())
      let result = sync.run(mode: .cleanupResiduals, requestId: id)
      if !result.success && !FileManager.default.fileExists(atPath: reply.path) {
        failure("清理未完成，请重新扫描并核对备份")
      }
    }
  }

  /// 打开齐我助手。
  ///
  /// 助手随输入法一起分发，嵌在 Qiwo.app/Contents/Helpers/ 里——用户只看到
  /// 一个应用，不需要另外装。设置、方案管理与更新检查都归它，与 Windows 一致
  /// （那边托盘里的「WebDAV 同步设置」已经退役，安装包内置 qiwo-companion.exe）。
  ///
  /// 走 NSWorkspace 而不是 Process：助手是个 .app，需要正常的启动语义
  /// （已在运行时前置到最前，而不是再拉起一个实例）。
  func openCompanion() {
    let helpers = Bundle.main.bundleURL
      .appendingPathComponent("Contents/Helpers", isDirectory: true)
    let candidates = (try? FileManager.default.contentsOfDirectory(
      at: helpers, includingPropertiesForKeys: nil)) ?? []
    guard let app = candidates.first(where: { $0.pathExtension == "app" }) else {
      // 内置失败时（发布流程没取到助手）退回旧的设置窗口，而不是什么都不发生
      NSLog("Qiwo Companion not bundled; falling back to the built-in settings window")
      openWebDavSettings()
      return
    }

    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    NSWorkspace.shared.openApplication(at: app, configuration: config) { _, error in
      if let error {
        NSLog("Qiwo Companion launch failed: \(error.localizedDescription)")
      }
    }
  }

  func openWebDavSettings() {
    if webdavSettingsController == nil {
      webdavSettingsController = QiwoSyncSettingsController()
    }
    webdavSettingsController?.showWindow(nil)
    webdavSettingsController?.window?.makeKeyAndOrderFront(nil)
  }

  func openLogFolder() {
    NSWorkspace.shared.open(QiwoApp.logDir)
  }

  func openRimeFolder() {
    NSWorkspace.shared.open(QiwoApp.userDir)
  }

  func checkForUpdates() {
    if updateController.updater.canCheckForUpdates {
      print("Checking for updates")
      updateController.updater.checkForUpdates()
    } else {
      print("Cannot check for updates")
    }
  }

  func openWiki() {
    NSWorkspace.shared.open(Self.rimeWikiURL)
  }

  static func showMessage(msgText: String?) {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .provisional]) { _, error in
      if let error = error {
        print("User notification authorization error: \(error.localizedDescription)")
      }
    }
    center.getNotificationSettings { settings in
      if (settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional) && settings.alertSetting == .enabled {
        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("Qiwo", comment: "")
        if let msgText = msgText {
          content.subtitle = msgText
        }
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: Self.notificationIdentifier, content: content, trigger: nil)
        center.add(request) { error in
          if let error = error {
            print("User notification request error: \(error.localizedDescription)")
          }
        }
      }
    }
  }

  func setupRime() {
    createDirIfNotExist(path: QiwoApp.userDir)
    createDirIfNotExist(path: QiwoApp.logDir)
    // 此前这里会把 SharedSupport/rime-frost/ 整棵树拷进 ~/Library/Rime，
    // 且只拷目标端不存在的文件——于是新版本修好的方案、词典、lua 脚本永远
    // 到不了已经跑过一次 app 的用户，首次运行中断还会留下残缺且无法自愈的
    // 数据。现在内置数据由 Makefile 的 stage-shared-data 扁平铺进
    // SharedSupport（即 shared_data_dir 本身），共享层整体随安装覆盖，
    // 用户目录只放个人文件，与 Windows / Linux 一致。
    // swiftlint:disable identifier_name
    let notification_handler: @convention(c) (UnsafeMutableRawPointer?, RimeSessionId, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = notificationHandler
    let context_object = Unmanaged.passUnretained(self).toOpaque()
    // swiftlint:enable identifier_name
    rimeAPI.set_notification_handler(notification_handler, context_object)

    var qiwoTraits = RimeTraits.rimeStructInit()
    qiwoTraits.setCString(Bundle.main.sharedSupportPath!, to: \.shared_data_dir)
    qiwoTraits.setCString(QiwoApp.userDir.path(), to: \.user_data_dir)
    qiwoTraits.setCString(QiwoApp.logDir.path(), to: \.log_dir)
    qiwoTraits.setCString("Qiwo", to: \.distribution_code_name)
    qiwoTraits.setCString("齐我输入法", to: \.distribution_name)
    qiwoTraits.setCString(Bundle.main.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as! String, to: \.distribution_version)
    qiwoTraits.setCString("rime.qiwo", to: \.app_name)
    rimeAPI.setup(&qiwoTraits)
  }

  func startRime(fullCheck: Bool) {
    print("Initializing la rime...")
    rimeAPI.initialize(nil)
    // check for configuration updates
    if rimeAPI.start_maintenance(fullCheck) {
      // update squirrel config
      // print("[DEBUG] maintenance suceeds")
      _ = rimeAPI.deploy_config_file("squirrel.yaml", "config_version")
    } else {
      // print("[DEBUG] maintenance fails")
    }
  }

  func loadSettings() {
    config = QiwoConfig()
    if !config!.openBaseConfig() {
      return
    }

    enableNotifications = config!.getString("show_notifications_when") != "never"
    if let panel = panel, let config = self.config {
      panel.load(config: config, forDarkMode: false)
      panel.load(config: config, forDarkMode: true)
    }
  }

  func loadSettings(for schemaID: String) {
    if schemaID.count == 0 || schemaID.first == "." {
      return
    }
    let schema = QiwoConfig()
    if let panel = panel, let config = self.config {
      if schema.open(schemaID: schemaID, baseConfig: config) && schema.has(section: "style") {
        panel.load(config: schema, forDarkMode: false)
        panel.load(config: schema, forDarkMode: true)
      } else {
        panel.load(config: config, forDarkMode: false)
        panel.load(config: config, forDarkMode: true)
      }
    }
    schema.close()
  }

  // prevent freezing the system
  func problematicLaunchDetected() -> Bool {
    var detected = false
    let logFile = FileManager.default.temporaryDirectory.appendingPathComponent("squirrel_launch.json", conformingTo: .json)
    // print("[DEBUG] archive: \(logFile)")
    do {
      let archive = try Data(contentsOf: logFile, options: [.uncached])
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .millisecondsSince1970
      let previousLaunch = try decoder.decode(Date.self, from: archive)
      if previousLaunch.timeIntervalSinceNow >= -2 {
        detected = true
      }
    } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {

    } catch {
      print("Error occurred during processing launch time archive: \(error.localizedDescription)")
      return detected
    }
    do {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .millisecondsSince1970
      let record = try encoder.encode(Date.now)
      try record.write(to: logFile)
    } catch {
      print("Error occurred during saving launch time to archive: \(error.localizedDescription)")
    }
    return detected
  }

  // add an awakeFromNib item so that we can set the action method.  Note that
  // any menuItems without an action will be disabled when displayed in the Text
  // Input Menu.
  func addObservers() {
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: nil, using: workspaceWillPowerOff)

    let notifCenter = DistributedNotificationCenter.default()
    notifCenter.addObserver(forName: .init("QiwoReloadNotification"), object: nil, queue: nil, using: rimeNeedsReload)
    notifCenter.addObserver(forName: .init("QiwoSyncNotification"), object: nil, queue: nil, using: rimeNeedsSync)
    notifCenter.addObserver(forName: .init("QiwoCleanupNotification"), object: nil, queue: .main, using: cleanupRequested)
    notifCenter.addObserver(forName: .init("QiwoWebDavSyncNotification"), object: nil, queue: nil, using: webDavSyncRequested)
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    print("Qiwo is quitting.")
    rimeAPI.cleanup_all_sessions()
    return .terminateNow
  }

}

private func notificationHandler(contextObject: UnsafeMutableRawPointer?, sessionId: RimeSessionId, messageTypeC: UnsafePointer<CChar>?, messageValueC: UnsafePointer<CChar>?) {
  let delegate: QiwoApplicationDelegate = Unmanaged<QiwoApplicationDelegate>.fromOpaque(contextObject!).takeUnretainedValue()

  let messageType = messageTypeC.map { String(cString: $0) }
  let messageValue = messageValueC.map { String(cString: $0) }
  if messageType == "deploy" {
    switch messageValue {
    case "start":
      QiwoApplicationDelegate.showMessage(msgText: NSLocalizedString("deploy_start", comment: ""))
    case "success":
      QiwoApplicationDelegate.showMessage(msgText: NSLocalizedString("deploy_success", comment: ""))
    case "failure":
      QiwoApplicationDelegate.showMessage(msgText: NSLocalizedString("deploy_failure", comment: ""))
    default:
      break
    }
    return
  }
  // off
  if !delegate.enableNotifications {
    return
  }

  if messageType == "schema", let messageValue = messageValue, let schemaName = try? /^[^\/]*\/(.*)$/.firstMatch(in: messageValue)?.output.1 {
    delegate.showStatusMessage(msgTextLong: String(schemaName), msgTextShort: String(schemaName))
    return
  } else if messageType == "option" {
    let state = messageValue?.first != "!"
    let optionName = if state {
      messageValue
    } else {
      String(messageValue![messageValue!.index(after: messageValue!.startIndex)...])
    }
    if let optionName = optionName {
      optionName.withCString { name in
        let stateLabelLong = delegate.rimeAPI.get_state_label_abbreviated(sessionId, name, state, false)
        let stateLabelShort = delegate.rimeAPI.get_state_label_abbreviated(sessionId, name, state, true)
        let longLabel = stateLabelLong.str.map { String(cString: $0) }
        let shortLabel = stateLabelShort.str.map { String(cString: $0) }
        delegate.showStatusMessage(msgTextLong: longLabel, msgTextShort: shortLabel)
      }
    }
  }
}

private extension QiwoApplicationDelegate {
  func showStatusMessage(msgTextLong: String?, msgTextShort: String?) {
    if !(msgTextLong ?? "").isEmpty || !(msgTextShort ?? "").isEmpty {
      panel?.updateStatus(long: msgTextLong ?? "", short: msgTextShort ?? "")
    }
  }

  func shutdownRime() {
    config?.close()
    rimeAPI.finalize()
  }

  func workspaceWillPowerOff(_: Notification) {
    print("Finalizing before logging out.")
    self.shutdownRime()
  }

  func rimeNeedsReload(_: Notification) {
    print("Reloading rime on demand.")
    self.deploy()
  }

  func rimeNeedsSync(_: Notification) {
    print("Sync rime on demand.")
    self.syncUserData()
  }

  func webDavSyncRequested(_: Notification) {
    print("WebDAV sync on demand.")
    self.qiwoWebDavSync()
  }

  func createDirIfNotExist(path: URL) {
    let fileManager = FileManager.default
    if !fileManager.fileExists(atPath: path.path()) {
      do {
        try fileManager.createDirectory(at: path, withIntermediateDirectories: true)
      } catch {
        print("Error creating user data directory: \(path.path())")
      }
    }
  }

  // 删除：ensureCustomYaml / appendYamlPatchEntries /
  // ensureDefaultFrostCustomYaml / ensureFrostSchemaCustomYamls
  //
  // 它们把方案列表、switcher 的 F4 热键与 auto_commit_spacing 开关，用行级
  // 字符串拼接注入用户的 default.custom.yaml 与 rime_frost*.custom.yaml。
  // 锚点是 lines.firstIndex(where: { $0 == "patch:" }) 的精确匹配，用户若把
  // 首行写成 `patch: # 我的配置`（手改 Rime 配置里极常见）就匹配不上，于是
  // 追加第二个顶层 patch: 键；yaml-cpp 取后者，用户原有的整个 schema_list
  // 被静默丢弃。
  //
  // 这些设置现随 qiwo-rime-data 分发（其 default.yaml 与各方案文件），走 Rime
  // 正确的分层：分发层给默认值，用户在自己的 *.custom.yaml 里覆盖，我们只读
  // 不写。
}

extension NSApplication {
  var qiwoAppDelegate: QiwoApplicationDelegate {
    self.delegate as! QiwoApplicationDelegate
  }
}

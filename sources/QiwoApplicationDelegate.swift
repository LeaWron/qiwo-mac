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
  lazy var updateController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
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
      checkForUpdates()
    }

    completionHandler()
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
    _ = updateController
    panel = QiwoPanel(position: .zero)
    addObservers()
    startAutoSync()
  }

  func applicationWillTerminate(_ notification: Notification) {
    // swiftlint:disable:next notification_center_detachment
    NotificationCenter.default.removeObserver(self)
    DistributedNotificationCenter.default().removeObserver(self)
    for (center, token) in observationTokens { center.removeObserver(token) }
    observationTokens.removeAll()
    stopAutoSync()
    panel?.hide()
  }

  func deploy() { runSafeTask(action: "deploy") }
  func syncUserData() { runSafeTask(action: "local") }

  typealias WebDavSyncCompletion = (_ success: Bool, _ message: String) -> Void
  private var webdavSettingsController: QiwoSyncSettingsController?
  private var autoSyncTimer: Timer?
  private var autoSyncInterval = 0
  private var autoSyncDeadline: TimeInterval = 0
  private var autoSyncRunning = false
  private let nativeTaskGate = NSRecursiveLock()
  private let dictionaryLock = NSLock()
  private var dictionaryBusy = false
  private var dictionarySucceeded = false
  private var lastInputActivity = ProcessInfo.processInfo.systemUptime

  var dictionaryTaskActive: Bool {
    dictionaryLock.lock(); defer { dictionaryLock.unlock() }
    return dictionaryBusy
  }
  func canAccessRime() -> Bool {
    Thread.isMainThread && !dictionaryTaskActive && !rimeAPI.is_maintenance_mode()
  }

  func noteInputActivity() { lastInputActivity = ProcessInfo.processInfo.systemUptime }
  func dictionaryNotification(_ value: String?) -> Bool {
    dictionaryLock.lock(); defer { dictionaryLock.unlock() }
    guard dictionaryBusy else { return false }
    if value == "success" { dictionarySucceeded = true }
    if value == "failure" { dictionarySucceeded = false }
    return true
  }
  private func onMain<T>(_ work: () -> T) -> T {
    if Thread.isMainThread { return work() }
    return DispatchQueue.main.sync(execute: work)
  }
  private func setDictionaryBusy(_ value: Bool) {
    dictionaryLock.lock();dictionaryBusy = value
    if value { dictionarySucceeded = false }
    dictionaryLock.unlock()
  }
  private func waitAndReserveDictionary(_ id: String, phase: String) -> Bool {
    _ = QiwoWebDavSync.control(["native-task", "--id", id, "--phase", phase])
    while !QiwoWebDavSync.cancelled(id) {
      let ready = onMain {
        guard canAccessRime(),
              ProcessInfo.processInfo.systemUptime - lastInputActivity >= 5,
              QiwoInputController.inputIdle() else { return false }
        setDictionaryBusy(true)
        return true
      }
      if ready { return true }
      Thread.sleep(forTimeInterval: 0.2)
    }
    return false
  }
  private func runDictionary(_ id: String, exportOnly: Bool) -> Bool {
    guard waitAndReserveDictionary(id, phase: exportOnly ? "waiting-export" : "waiting-merge") else { return false }
    defer { setDictionaryBusy(false) }
    _ = QiwoWebDavSync.control(["native-task", "--id", id, "--phase", exportOnly ? "exporting" : "merging"])
    if exportOnly {
      onMain { rimeAPI.cleanup_all_sessions() }
      return qiwo_rime_export_own_snapshots(rime_get_api_stdbool()) != 0
    }
    let started = onMain { qiwo_rime_start_snapshot_merge(rime_get_api_stdbool()) != 0 }
    guard started else { return false }
    // Joining is off the input thread. Never terminate an in-progress native write.
    rimeAPI.join_maintenance_thread()
    dictionaryLock.lock(); defer { dictionaryLock.unlock() }
    return dictionarySucceeded
  }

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
    guard Thread.isMainThread else {
      DispatchQueue.main.async { self.checkForUpdates() }
      return
    }
    NSApp.activate(ignoringOtherApps: true)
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
    let pending = qiwo_rime_has_pending_deployment(rime_get_api_stdbool(), QiwoApp.userDir.path) != 0
    if (fullCheck || !pending) && rimeAPI.start_maintenance(fullCheck) {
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
  private var observationTokens: [(NotificationCenter, NSObjectProtocol)] = []

  func addObservers() {
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(safeSyncRequested(_:)), name: .init("QiwoSafeSyncNotification"), object: nil)
    let center = NSWorkspace.shared.notificationCenter
    observationTokens.append((center, center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main, using: workspaceWillPowerOff)))

    let notifCenter = DistributedNotificationCenter.default()
    observationTokens.append((notifCenter, notifCenter.addObserver(forName: .init("QiwoCheckUpdatesNotification"), object: nil, queue: .main) { [weak self] _ in
      self?.checkForUpdates()
    }))
    observationTokens.append((notifCenter, notifCenter.addObserver(forName: .init("QiwoSettingsNotification"), object: nil, queue: .main) { [weak self] _ in
      self?.openWebDavSettings()
      NSApp.activate(ignoringOtherApps: true)
    }))
    observationTokens.append((notifCenter, notifCenter.addObserver(forName: .init("QiwoReloadNotification"), object: nil, queue: nil, using: rimeNeedsReload)))
    observationTokens.append((notifCenter, notifCenter.addObserver(forName: .init("QiwoSyncNotification"), object: nil, queue: nil, using: rimeNeedsSync)))
    observationTokens.append((notifCenter, notifCenter.addObserver(forName: .init("QiwoCleanupNotification"), object: nil, queue: .main, using: cleanupRequested)))
    observationTokens.append((notifCenter, notifCenter.addObserver(forName: .init("QiwoWebDavSyncNotification"), object: nil, queue: nil, using: webDavSyncRequested)))
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    print("Qiwo is quitting.")
    if canAccessRime() { rimeAPI.cleanup_all_sessions() }
    return .terminateNow
  }

}

private func notificationHandler(contextObject: UnsafeMutableRawPointer?, sessionId: RimeSessionId, messageTypeC: UnsafePointer<CChar>?, messageValueC: UnsafePointer<CChar>?) {
  let delegate: QiwoApplicationDelegate = Unmanaged<QiwoApplicationDelegate>.fromOpaque(contextObject!).takeUnretainedValue()

  let messageType = messageTypeC.map { String(cString: $0) }
  let messageValue = messageValueC.map { String(cString: $0) }
  if messageType == "deploy" {
    if delegate.dictionaryNotification(messageValue) { return }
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
  if Thread.isMainThread, messageType == "option", let value = messageValue,
     value == "auto_commit_spacing" || value == "!auto_commit_spacing" {
    delegate.config?.invalidateAutoCommitSpacing()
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
  private func safeReply(_ requestId: String, ok: Bool, message: String, accepted: Bool = false) {
    let suffix = accepted ? "accepted" : "result"
    let path = QiwoApp.userDir.appendingPathComponent(".qiwo-sync/native-requests/\(requestId).\(suffix).json")
    try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONSerialization.data(withJSONObject: ["ok": ok, "message": message]) {
      try? data.write(to: path, options: .atomic)
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }
  }
  @objc private func safeSyncRequested(_ notification: Notification) {
    guard let id = notification.userInfo?["requestId"] as? String,
          id.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
          let action = notification.userInfo?["action"] as? String,
          ["sync", "merge", "deploy"].contains(action) else { return }
    runSafeTask(action: action, requestId: id)
  }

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
    stopAutoSync()
    guard nativeTaskGate.try() else { return }
    defer { nativeTaskGate.unlock() }
    guard canAccessRime() else { return }
    setDictionaryBusy(true)
    shutdownRime()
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

extension QiwoApplicationDelegate {
  func qiwoWebDavSync() { runSafeTask(action: "sync") }
  func qiwoWebDavSync(settings: QiwoWebDavSettings, password: String, completion: @escaping WebDavSyncCompletion) {
    runSafeTask(action: "sync", settings: settings, password: password, completion: completion)
  }
  private func runSafeTask(action: String, settings provided: QiwoWebDavSettings? = nil,
                           password providedPassword: String? = nil, requestId: String? = nil,
                           completion: WebDavSyncCompletion? = nil) {
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      guard nativeTaskGate.try() else {
        completion?(false, "另一项同步、部署或清理任务正在进行")
        if let requestId { safeReply(requestId, ok: false, message: "任务冲突，请稍后重试") }
        return
      }
      defer { nativeTaskGate.unlock() }
      let settings = provided ?? QiwoWebDavSettings.load()
      let phase = action == "deploy" ? "waiting-deploy" : action == "merge" ? "waiting-merge" : "waiting-export"
      let begun = QiwoWebDavSync.control(["native-task", "--owner-pid", String(ProcessInfo.processInfo.processIdentifier), "--phase", phase])
      guard begun.ok, begun.output.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
        completion?(false, "无法创建原生同步任务")
        if let requestId { safeReply(requestId, ok: false, message: "无法创建原生任务") }
        return
      }
      let id = begun.output
      if let requestId { safeReply(requestId, ok: true, message: id, accepted: true) }
      var ok = true
      var fileOK = true
      if action == "deploy" {
        let token = QiwoWebDavSync.control(["apply-state", "--kind", "deploy"])
        ok = token.ok && waitAndReserveDictionary(id, phase: "waiting-deploy")
        if ok {
          _ = QiwoWebDavSync.control(["native-task", "--id", id, "--phase", "deploying"])
          onMain { shutdownRime() }
          rimeAPI.initialize(nil)
          // finalize unloads deployment modules; deploy() does not reload them.
          rimeAPI.deployer_initialize(nil)
          let deployed = rimeAPI.deploy()
          let configured = rimeAPI.deploy_config_file("squirrel.yaml", "config_version")
          rimeAPI.join_maintenance_thread()
          onMain { loadSettings() }
          setDictionaryBusy(false)
          ok = deployed && configured
        }
        if token.ok {
          let outcome = ok ? "succeeded" : QiwoWebDavSync.cancelled(id) ? "cancelled" : "failed"
          ok = QiwoWebDavSync.control(["apply-state", "--complete", token.output, "--outcome", outcome]).ok && ok
        }
      } else {
        if action != "merge" {
          ok = runDictionary(id, exportOnly: true)
          if ok && action == "sync" && !QiwoWebDavSync.cancelled(id) {
            _ = QiwoWebDavSync.control(["native-task", "--id", id, "--phase", "network"])
            let result = QiwoWebDavSync(settings: settings, password: providedPassword ?? QiwoKeychain.loadPassword())
              .run(mode: .sync, nativeTaskId: id)
            fileOK = result.success
            let notice = QiwoWebDavSync.control(["sync-state", "--notify-deploy"])
            if notice.ok { Self.showMessage(msgText: "配置或词典已更新，请在齐我助手中查看变更并手动部署。") }
          }
        }
        if ok && !QiwoWebDavSync.cancelled(id) {
          let pending = QiwoWebDavSync.control(["sync-state", "--pending", "merge"])
          if pending.ok || action == "local" {
            let token = QiwoWebDavSync.control(["apply-state", "--kind", "merge"])
            ok = token.ok && runDictionary(id, exportOnly: false)
            if token.ok {
              let outcome = ok ? "succeeded" : QiwoWebDavSync.cancelled(id) ? "cancelled" : "failed"
              ok = QiwoWebDavSync.control(["apply-state", "--complete", token.output, "--outcome", outcome]).ok && ok
            }
          } else if pending.code != 10 { ok = false }
        }
        ok = ok && fileOK
      }
      let cancelled = QiwoWebDavSync.cancelled(id)
      _ = QiwoWebDavSync.control(["native-task", "--id", id, "--phase", cancelled ? "cancelled" : ok ? "succeeded" : "failed"])
      let message = cancelled ? "任务已取消，已应用内容及待处理记录已保留" : ok ? "任务已完成，请查看词库合并及待部署状态" : "任务未全部完成，请查看文件同步与词库合并状态"
      completion?(ok && !cancelled, message)
      if let requestId { safeReply(requestId, ok: ok && !cancelled, message: message) }
    }
  }

  func startAutoSync() {
    autoSyncTimer?.invalidate()
    autoSyncTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.performAutoSync() }
  }
  func stopAutoSync() { autoSyncTimer?.invalidate(); autoSyncTimer = nil }
  private func performAutoSync() {
    let settings = QiwoWebDavSettings.load()
    let interval = settings.autoSync ? settings.syncIntervalMinutes : 0
    let now = ProcessInfo.processInfo.systemUptime
    if interval != autoSyncInterval { autoSyncInterval = interval; autoSyncDeadline = now + Double(interval) * 60 }
    guard interval > 0, !autoSyncRunning, now >= autoSyncDeadline else { return }
    autoSyncRunning = true
    runSafeTask(action: "sync", settings: settings) { [weak self] _, message in
      DispatchQueue.main.async {
        guard let self else { return }
        self.autoSyncRunning = false
        let delay = message == "另一项同步、部署或清理任务正在进行" ? 5 : Double(self.autoSyncInterval) * 60
        self.autoSyncDeadline = ProcessInfo.processInfo.systemUptime + delay
      }
    }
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
      guard onMain({ canAccessRime() }) else { failure("输入法正在维护，请稍后重试"); return }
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
}

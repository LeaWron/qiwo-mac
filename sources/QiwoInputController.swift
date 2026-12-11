//
//  QiwoInputController.swift
//  Qiwo
//
//  Created by Leo Liu on 5/7/24.
//

import InputMethodKit

final class QiwoInputController: IMKInputController {
  private static let controllers = NSHashTable<QiwoInputController>.weakObjects()
  static func inputIdle() -> Bool {
    for controller in controllers.allObjects {
      if !controller.preedit.isEmpty || controller.chordKeyCount > 0 { return false }
      if controller.session != 0 {
        var context = RimeContext_stdbool.rimeStructInit()
        if controller.rimeAPI.get_context(controller.session, &context) {
          let composing = context.composition.length > 0 || context.menu.num_candidates > 0
          controller.rimeAPI.free_context(&context)
          if composing { return false }
        }
      }
    }
    return true
  }
  private static let keyRollOver = 50
  private static var unknownAppCnt: UInt = 0

  private weak var client: IMKTextInput?
  private let rimeAPI: RimeApi_stdbool = rime_get_api_stdbool().pointee
  private var preedit: String = ""
  private var selRange: NSRange = .empty
  private var caretPos: Int = 0
  private static let relevantModifiers: NSEvent.ModifierFlags = [.shift, .control, .option, .command, .capsLock]
  private var lastModifiers: NSEvent.ModifierFlags = .init()
  private var session: RimeSessionId = 0
  private var schemaId: String = ""
  private var inlinePreedit = false
  private var inlineCandidate = false
  // for chord-typing
  private var chordKeyCodes: [UInt32] = .init(repeating: 0, count: QiwoInputController.keyRollOver)
  private var chordModifiers: [UInt32] = .init(repeating: 0, count: QiwoInputController.keyRollOver)
  private var chordKeyCount: Int = 0
  private var chordTimer: Timer?
  private var chordDuration: TimeInterval = 0
  private var currentApp: String = ""

  private struct CommitSurroundingText {
    let beforeCursor: String?
    let afterCursor: String?
  }

  // swiftlint:disable:next cyclomatic_complexity
  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    guard let event = event else { return false }
    let delegate = NSApp.qiwoAppDelegate
    guard delegate.canAccessRime() else { return false }
    delegate.noteInputActivity()
    let modifiers = event.modifierFlags.intersection(Self.relevantModifiers)
    let changes = lastModifiers.symmetricDifference(modifiers)

    // Return true to indicate the the key input was received and dealt with.
    // Key processing will not continue in that case.  In other words the
    // system will not deliver a key down event to the application.
    // Returning false means the original key down will be passed on to the client.
    var handled = false

    if session == 0 || !rimeAPI.find_session(session) {
      createSession()
      if session == 0 {
        return false
      }
    }

    self.client ?= sender as? IMKTextInput
    if let app = client?.bundleIdentifier(), currentApp != app {
      currentApp = app
      updateAppOptions()
    }

    switch event.type {
    case .flagsChanged:
      if lastModifiers == modifiers {
        handled = true
        break
      }
      // print("[DEBUG] FLAGSCHANGED client: \(sender ?? "nil"), modifiers: \(modifiers)")
      let rimeModifiers: UInt32 = QiwoKeycode.osxModifiersToRime(modifiers: modifiers)
      // For flags-changed event, keyCode is available since macOS 10.15 (#715)
      // Some remote desktop software (e.g. Parsec) sends flagsChanged events with
      // keyCode defaulting to 0 (kVK_ANSI_A) instead of the actual modifier keycode,
      // causing a ghost 'a' keypress. Validate and infer the correct keycode from
      // the changed modifier flags when necessary. (#825)
      func keycode(for flag: NSEvent.ModifierFlags) -> UInt32 {
        let fallback = QiwoKeycode.inferModifierKeycode(from: flag)!
        let physical: UInt16
        switch Int(event.keyCode) {
        case kVK_RightShift where flag == .shift,
             kVK_RightControl where flag == .control,
             kVK_RightOption where flag == .option,
             kVK_RightCommand where flag == .command:
          physical = event.keyCode
        default:
          physical = fallback
        }
        return QiwoKeycode.osxKeycodeToRime(keycode: physical, keychar: nil, shift: false, caps: false)
      }

      if changes.contains(.capsLock) {
        // Rime expects the lock state preceding the transition.
        _ = processKey(keycode(for: .capsLock), modifiers: rimeModifiers ^ kLockMask.rawValue)
      }

      // Need to process release before modifier down. Because
      // sometimes release event is delayed to next modifier keydown.
      var buffer = [(keycode: UInt32, modifier: UInt32)]()
      for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] where changes.contains(flag) {
        let rimeKeycode = keycode(for: flag)
        if modifiers.contains(flag) { // New modifier
          buffer.append((keycode: rimeKeycode, modifier: rimeModifiers))
        } else { // Release
          buffer.insert((keycode: rimeKeycode, modifier: rimeModifiers | kReleaseMask.rawValue), at: 0)
        }
      }
      for (keycode, modifier) in buffer {
        _ = processKey(keycode, modifiers: modifier)
      }

      lastModifiers = modifiers
      rimeUpdate()

    case .keyDown:
      lastModifiers = modifiers
      // ignore Command+X hotkeys.
      if modifiers.contains(.command) {
        break
      }

      let keyCode = event.keyCode
      var keyChars = event.charactersIgnoringModifiers
      let capitalModifiers = modifiers.isSubset(of: [.shift, .capsLock])
      if let code = keyChars?.first,
         (capitalModifiers && !code.isLetter) || (!capitalModifiers && !code.isASCII) {
        keyChars = event.characters
      }
      // print("[DEBUG] KEYDOWN client: \(sender ?? "nil"), modifiers: \(modifiers), keyCode: \(keyCode), keyChars: [\(keyChars ?? "empty")]")

      // translate osx keyevents to rime keyevents
      if let char = keyChars?.first {
        let rimeKeycode = QiwoKeycode.osxKeycodeToRime(keycode: keyCode, keychar: char,
                                                           shift: modifiers.contains(.shift),
                                                           caps: modifiers.contains(.capsLock))
        if rimeKeycode != 0 {
          let rimeModifiers = QiwoKeycode.osxModifiersToRime(modifiers: modifiers)
          handled = processKey(rimeKeycode, modifiers: rimeModifiers)
          rimeUpdate()
          if !handled {
            handled = commitDirectInputIfNeeded(event: event, text: event.characters)
          }
        }
      }

    default:
      break
    }

    return handled
  }

  func selectCandidate(_ index: Int) -> Bool {
    guard NSApp.qiwoAppDelegate.canAccessRime() else { return false }
    NSApp.qiwoAppDelegate.noteInputActivity()
    let success = rimeAPI.select_candidate_on_current_page(session, index)
    if success {
      rimeUpdate()
    }
    return success
  }

  // swiftlint:disable:next identifier_name
  func page(up: Bool) -> Bool {
    guard NSApp.qiwoAppDelegate.canAccessRime() else { return false }
    var handled = false
    handled = rimeAPI.change_page(session, up)
    if handled {
      rimeUpdate()
    }
    return handled
  }

  func moveCaret(forward: Bool) -> Bool {
    guard NSApp.qiwoAppDelegate.canAccessRime() else { return false }
    let currentCaretPos = rimeAPI.get_caret_pos(session)
    guard let input = rimeAPI.get_input(session) else { return false }
    if forward {
      if currentCaretPos <= 0 {
        return false
      }
      rimeAPI.set_caret_pos(session, currentCaretPos - 1)
    } else {
      let inputStr = String(cString: input)
      if currentCaretPos >= inputStr.utf8.count {
        return false
      }
      rimeAPI.set_caret_pos(session, currentCaretPos + 1)
    }
    rimeUpdate()
    return true
  }

  override func recognizedEvents(_ sender: Any!) -> Int {
    // print("[DEBUG] recognizedEvents:")
    return Int(NSEvent.EventTypeMask.Element(arrayLiteral: .keyDown, .flagsChanged).rawValue)
  }

  override func activateServer(_ sender: Any!) {
    lastModifiers = NSEvent.modifierFlags.intersection(Self.relevantModifiers)
    self.client ?= sender as? IMKTextInput
    // print("[DEBUG] activateServer:")
    guard NSApp.qiwoAppDelegate.canAccessRime() else { return }
    var keyboardLayout = NSApp.qiwoAppDelegate.config?.getString("keyboard_layout") ?? ""
    if keyboardLayout == "last" || keyboardLayout == "" {
      keyboardLayout = ""
    } else if keyboardLayout == "default" {
      keyboardLayout = "com.apple.keylayout.ABC"
    } else if !keyboardLayout.hasPrefix("com.apple.keylayout.") {
      keyboardLayout = "com.apple.keylayout.\(keyboardLayout)"
    }
    if keyboardLayout != "" {
      client?.overrideKeyboard(withKeyboardNamed: keyboardLayout)
    }
    preedit = ""
  }

  override init!(server: IMKServer!, delegate: Any!, client: Any!) {
    self.client = client as? IMKTextInput
    // print("[DEBUG] initWithServer: \(server ?? .init()) delegate: \(delegate ?? "nil") client:\(client ?? "nil")")
    super.init(server: server, delegate: delegate, client: client)
    precondition(Thread.isMainThread)
    Self.controllers.add(self)
    createSession()
  }

  override func deactivateServer(_ sender: Any!) {
    lastModifiers = []
    // print("[DEBUG] deactivateServer: \(sender ?? "nil")")
    hidePalettes()
    commitComposition(sender)
    client = nil
  }

  override func hidePalettes() {
    NSApp.qiwoAppDelegate.panel?.hide()
    super.hidePalettes()
  }

  /*!
   @method
   @abstract   Called when a user action was taken that ends an input session.
   Typically triggered by the user selecting a new input method
   or keyboard layout.
   @discussion When this method is called your controller should send the
   current input buffer to the client via a call to
   insertText:replacementRange:.  Additionally, this is the time
   to clean up if that is necessary.
   */
  override func commitComposition(_ sender: Any!) {
    guard NSApp.qiwoAppDelegate.canAccessRime() else { return }
    self.client ?= sender as? IMKTextInput
    // print("[DEBUG] commitComposition: \(sender ?? "nil")")
    //  commit raw input
    if session != 0 {
      if let input = rimeAPI.get_input(session) {
        commit(string: String(cString: input), bypassSpacing: true)
        rimeAPI.clear_composition(session)
      }
    }
  }

  override func menu() -> NSMenu! {
    let deploy = NSMenuItem(title: NSLocalizedString("Deploy", comment: "Menu item"), action: #selector(deploy), keyEquivalent: "`")
    deploy.target = self
    deploy.keyEquivalentModifierMask = [.control, .option]
    let sync = NSMenuItem(title: NSLocalizedString("Sync user data", comment: "Menu item"), action: #selector(syncUserData), keyEquivalent: "")
    sync.target = self
    let logDir = NSMenuItem(title: NSLocalizedString("Logs...", comment: "Menu item"), action: #selector(openLogFolder), keyEquivalent: "")
    logDir.target = self
    let setting = NSMenuItem(title: NSLocalizedString("Settings...", comment: "Menu item"), action: #selector(openRimeFolder), keyEquivalent: "")
    setting.target = self
    let wiki = NSMenuItem(title: NSLocalizedString("Rime Wiki...", comment: "Menu item"), action: #selector(openWiki), keyEquivalent: "")
    wiki.target = self
    let update = NSMenuItem(title: NSLocalizedString("Check for updates...", comment: "Menu item"), action: #selector(checkForUpdates), keyEquivalent: "")
    update.target = self

    let menu = NSMenu()
    menu.addItem(deploy)
    menu.addItem(sync)
    menu.addItem(NSMenuItem.separator())
    let webdavSync = NSMenuItem(title: NSLocalizedString("WebDAV Sync", comment: "Menu item"), action: #selector(webdavSync), keyEquivalent: "")
    webdavSync.target = self
    menu.addItem(webdavSync)
    // 助手嵌在 Qiwo.app/Contents/Helpers/ 里随输入法一起装，用户只看到一个应用。
    // 设置、方案管理与更新检查都归它——与 Windows / Linux 一致。原先这里还有一条
    // 「WebDAV Settings...」打开内建设置窗，助手把它的字段与动作都覆盖了（同一份
    // webdav.plist + 同一个钥匙串条目），已退役；设置窗本身留作助手缺席时的兜底，
    // 见 openCompanion 的回退路径。
    let companion = NSMenuItem(title: NSLocalizedString("Qiwo Companion...", comment: "Menu item"), action: #selector(openCompanion), keyEquivalent: "")
    companion.target = self
    menu.addItem(companion)
    menu.addItem(NSMenuItem.separator())
    menu.addItem(logDir)
    menu.addItem(setting)
    menu.addItem(wiki)
    menu.addItem(update)

    return menu
  }

  @objc func deploy() {
    NSApp.qiwoAppDelegate.deploy()
  }

  @objc func syncUserData() {
    NSApp.qiwoAppDelegate.syncUserData()
  }

  @objc func webdavSync() {
    NSApp.qiwoAppDelegate.qiwoWebDavSync()
  }

  @objc func openCompanion() {
    NSApp.qiwoAppDelegate.openCompanion()
  }

  @objc func openLogFolder() {
    NSApp.qiwoAppDelegate.openLogFolder()
  }

  @objc func openRimeFolder() {
    NSApp.qiwoAppDelegate.openRimeFolder()
  }

  @objc func checkForUpdates() {
    NSApp.qiwoAppDelegate.checkForUpdates()
  }

  @objc func openWiki() {
    NSApp.qiwoAppDelegate.openWiki()
  }

  deinit {
    destroySession()
  }
}

private extension QiwoInputController {

  func onChordTimer(_: Timer) {
    guard NSApp.qiwoAppDelegate.canAccessRime() else { clearChord(); return }
    // chord release triggered by timer
    var processedKeys = false
    if chordKeyCount > 0 && session != 0 {
      // simulate key-ups
      for i in 0..<chordKeyCount {
        let handled = rimeAPI.process_key(session, Int32(chordKeyCodes[i]), Int32(chordModifiers[i] | kReleaseMask.rawValue))
        if handled {
          processedKeys = true
        }
      }
    }
    clearChord()
    if processedKeys {
      rimeUpdate()
    }
  }

  func updateChord(keycode: UInt32, modifiers: UInt32) {
    // print("[DEBUG] update chord: {\(chordKeyCodes)} << \(keycode)")
    for i in 0..<chordKeyCount where chordKeyCodes[i] == keycode {
      return
    }
    if chordKeyCount >= Self.keyRollOver {
      // you are cheating. only one human typist (fingers <= 10) is supported.
      return
    }
    chordKeyCodes[chordKeyCount] = keycode
    chordModifiers[chordKeyCount] = modifiers
    chordKeyCount += 1
    // reset timer
    if let timer = chordTimer, timer.isValid {
      timer.invalidate()
    }
    chordDuration = 0.1
    if let duration = NSApp.qiwoAppDelegate.config?.getDouble("chord_duration"), duration > 0 {
      chordDuration = duration
    }
    chordTimer = Timer.scheduledTimer(withTimeInterval: chordDuration, repeats: false, block: onChordTimer)
  }

  func clearChord() {
    chordKeyCount = 0
    if let timer = chordTimer {
      if timer.isValid {
        timer.invalidate()
      }
      chordTimer = nil
    }
  }

  func createSession() {
    guard NSApp.qiwoAppDelegate.canAccessRime() else { return }
    let app = client?.bundleIdentifier() ?? {
      QiwoInputController.unknownAppCnt &+= 1
      return "UnknownApp\(QiwoInputController.unknownAppCnt)"
    }()
    print("createSession: \(app)")
    currentApp = app
    session = rimeAPI.create_session()
    schemaId = ""

    if session != 0 {
      rimeAPI.set_option(session, "auto_commit_spacing", fallbackAutoCommitSpacingEnabled())
      updateAppOptions()
    }
  }

  func updateAppOptions() {
    if currentApp == "" {
      return
    }
    if let appOptions = NSApp.qiwoAppDelegate.config?.getAppOptions(currentApp) {
      for (key, value) in appOptions {
        print("set app option: \(key) = \(value)")
        rimeAPI.set_option(session, key, value)
      }
    }
  }

  func destroySession() {
    guard NSApp.qiwoAppDelegate.canAccessRime() else { return }
    // print("[DEBUG] destroySession:")
    if session != 0 {
      _ = rimeAPI.destroy_session(session)
      session = 0
    }
    clearChord()
  }

  func processKey(_ rimeKeycode: UInt32, modifiers rimeModifiers: UInt32) -> Bool {
    // TODO add special key event preprocessing here

    // with linear candidate list, arrow keys may behave differently.
    if let panel = NSApp.qiwoAppDelegate.panel {
      if panel.linear != rimeAPI.get_option(session, "_linear") {
        rimeAPI.set_option(session, "_linear", panel.linear)
      }
      // with vertical text, arrow keys may behave differently.
      if panel.vertical != rimeAPI.get_option(session, "_vertical") {
        rimeAPI.set_option(session, "_vertical", panel.vertical)
      }
    }

    let handled = rimeAPI.process_key(session, Int32(rimeKeycode), Int32(rimeModifiers))
    // print("[DEBUG] rime_keycode: \(rimeKeycode), rime_modifiers: \(rimeModifiers), handled = \(handled)")

    // TODO add special key event postprocessing here

    if !handled {
      let isVimBackInCommandMode = rimeKeycode == XK_Escape || ((rimeModifiers & kControlMask.rawValue != 0) && (rimeKeycode == XK_c || rimeKeycode == XK_C || rimeKeycode == XK_bracketleft))
      if isVimBackInCommandMode && rimeAPI.get_option(session, "vim_mode") &&
          !rimeAPI.get_option(session, "ascii_mode") {
        rimeAPI.set_option(session, "ascii_mode", true)
        // print("[DEBUG] turned Chinese mode off in vim-like editor's command mode")
      }
    } else {
      let isChordingKey = switch Int32(rimeKeycode) {
      case XK_space...XK_asciitilde, XK_Control_L, XK_Control_R, XK_Alt_L, XK_Alt_R, XK_Shift_L, XK_Shift_R:
        true
      default:
        false
      }
      if isChordingKey && rimeAPI.get_option(session, "_chord_typing") {
        updateChord(keycode: rimeKeycode, modifiers: rimeModifiers)
      } else if (rimeModifiers & kReleaseMask.rawValue) == 0 {
        // non-chording key pressed
        clearChord()
      }
    }

    return handled
  }

  func rimeConsumeCommittedText() {
    var commitText = RimeCommit.rimeStructInit()
    if rimeAPI.get_commit(session, &commitText) {
      if let text = commitText.text {
        commit(string: String(cString: text))
      }
      _ = rimeAPI.free_commit(&commitText)
    }
  }

  // swiftlint:disable:next cyclomatic_complexity
  func rimeUpdate() {
    // print("[DEBUG] rimeUpdate")
    rimeConsumeCommittedText()

    var status = RimeStatus_stdbool.rimeStructInit()
    if rimeAPI.get_status(session, &status) {
      // enable schema specific ui style
      // swiftlint:disable:next identifier_name
      if let schema_id = status.schema_id, schemaId == "" || schemaId != String(cString: schema_id) {
        schemaId = String(cString: schema_id)
        NSApp.qiwoAppDelegate.loadSettings(for: schemaId)
        // inline preedit
        if let panel = NSApp.qiwoAppDelegate.panel {
          inlinePreedit = (panel.inlinePreedit && !rimeAPI.get_option(session, "no_inline")) || rimeAPI.get_option(session, "inline")
          inlineCandidate = panel.inlineCandidate && !rimeAPI.get_option(session, "no_inline")
          // if not inline, embed soft cursor in preedit string
          rimeAPI.set_option(session, "soft_cursor", !inlinePreedit)
        }
      }
      _ = rimeAPI.free_status(&status)
    }

    var ctx = RimeContext_stdbool.rimeStructInit()
    if rimeAPI.get_context(session, &ctx) {
      // update preedit text
      let preedit = ctx.composition.preedit.map({ String(cString: $0) }) ?? ""

      let start = String.Index(preedit.utf8.index(preedit.utf8.startIndex, offsetBy: Int(ctx.composition.sel_start)), within: preedit) ?? preedit.startIndex
      let end = String.Index(preedit.utf8.index(preedit.utf8.startIndex, offsetBy: Int(ctx.composition.sel_end)), within: preedit) ?? preedit.startIndex
      let caretPos = String.Index(preedit.utf8.index(preedit.utf8.startIndex, offsetBy: Int(ctx.composition.cursor_pos)), within: preedit) ?? preedit.startIndex

      if inlineCandidate {
        var candidatePreview = ctx.commit_text_preview.map { String(cString: $0) } ?? ""
        let endOfCandidatePreview = candidatePreview.endIndex
        if inlinePreedit {
          // 左移光標後的情形：
          // preedit:             ^已選某些字[xiang zuo yi dong]|guangbiao$
          // commit_text_preview: ^已選某些字向左移動$
          // candidate_preview:   ^已選某些字[向左移動]|guangbiao$
          // 繼續翻頁至指定更短字詞的情形：
          // preedit:             ^已選某些字[xiang zuo]yidong|guangbiao$
          // commit_text_preview: ^已選某些字向左yidong$
          // candidate_preview:   ^已選某些字[向左]yidong|guangbiao$
          // 光標移至當前段落最左端的情形：
          // preedit:             ^已選某些字|[xiang zuo yi dong guang biao]$
          // commit_text_preview: ^已選某些字向左移動光標$
          // candidate_preview:   ^已選某些字|[向左移動光標]$
          // 討論：
          // preedit 與 commit_text_preview 中“已選某些字”部分一致
          // 因此，選中範圍即正在翻譯的碼段“向左移動”中，兩者的 start 值一致
          // 光標位置的範圍是 start ..= endOfCandidatePreview
          if caretPos >= end && caretPos < preedit.endIndex {
            // 從 preedit 截取光標後未翻譯的編碼“guangbiao”
            candidatePreview += preedit[caretPos...]
          }
        } else {
          // 翻頁至指定更短字詞的情形：
          // preedit:             ^已選某些字[xiang zuo]yidong|guangbiao$
          // commit_text_preview: ^已選某些字向左yidongguangbiao$
          // candidate_preview:   ^已選某些字[向左???]|$
          // 光標移至當前段落最左端，繼續翻頁至指定更短字詞的情形：
          // preedit:             ^已選某些字|[xiang zuo]yidongguangbiao$
          // commit_text_preview: ^已選某些字向左yidongguangbiao$
          // candidate_preview:   ^已選某些字|[向左]???$
          // FIXME: add librime APIs to support preview candidate without remaining code.
        }
        // preedit can contain additional prompt text before start:
        // ^(prompt)[selection]$
        let start = min(start, candidatePreview.endIndex)
        // caret can be either before or after the selected range.
        let caretPos = caretPos <= start ? caretPos : endOfCandidatePreview
        show(preedit: candidatePreview,
             selRange: NSRange(location: start.utf16Offset(in: candidatePreview),
                               length: candidatePreview.utf16.distance(from: start, to: candidatePreview.endIndex)),
             caretPos: caretPos.utf16Offset(in: candidatePreview))
      } else {
        if inlinePreedit {
          show(preedit: preedit, selRange: NSRange(location: start.utf16Offset(in: preedit), length: preedit.utf16.distance(from: start, to: end)), caretPos: caretPos.utf16Offset(in: preedit))
        } else {
          // TRICKY: display a non-empty string to prevent iTerm2 from echoing
          // each character in preedit. note this is a full-shape space U+3000;
          // using half shape characters like "..." will result in an unstable
          // baseline when composing Chinese characters.
          show(preedit: preedit.isEmpty ? "" : "　", selRange: NSRange(location: 0, length: 0), caretPos: 0)
        }
      }

      // update candidates
      let numCandidates = Int(ctx.menu.num_candidates)
      var candidates = [String]()
      var comments = [String]()
      for i in 0..<numCandidates {
        let candidate = ctx.menu.candidates[i]
        candidates.append(candidate.text.map { String(cString: $0) } ?? "")
        comments.append(candidate.comment.map { String(cString: $0) } ?? "")
      }
      var labels = [String]()
      // swiftlint:disable identifier_name
      if let select_keys = ctx.menu.select_keys {
        labels = String(cString: select_keys).map { String($0) }
      } else if let select_labels = ctx.select_labels {
        let pageSize = Int(ctx.menu.page_size)
        for i in 0..<pageSize {
          labels.append(select_labels[i].map { String(cString: $0) } ?? "")
        }
      }
      // swiftlint:enable identifier_name
      let page = Int(ctx.menu.page_no)
      let lastPage = ctx.menu.is_last_page

      let selRange = NSRange(location: start.utf16Offset(in: preedit), length: preedit.utf16.distance(from: start, to: end))
      showPanel(preedit: inlinePreedit ? "" : preedit, selRange: selRange, caretPos: caretPos.utf16Offset(in: preedit),
                candidates: candidates, comments: comments, labels: labels, highlighted: Int(ctx.menu.highlighted_candidate_index),
                page: page, lastPage: lastPage)
      _ = rimeAPI.free_context(&ctx)
    } else {
      hidePalettes()
    }
  }

  func commit(string: String, bypassSpacing: Bool = false) {
    guard let client = client else { return }
    // print("[DEBUG] commitString: \(string)")
    let autoCommitSpacing: Bool
    if bypassSpacing {
      autoCommitSpacing = false
    } else if session != 0 && rimeAPI.find_session(session) {
      autoCommitSpacing = rimeAPI.get_option(session, "auto_commit_spacing")
    } else {
      autoCommitSpacing = fallbackAutoCommitSpacingEnabled()
    }
    let surroundingText = autoCommitSpacing ? surroundingTextForCommit(client: client) : nil
    let formattedString = QiwoInputFormatter.formatCommitText(
      string,
      beforeCursor: surroundingText?.beforeCursor,
      afterCursor: surroundingText?.afterCursor,
      enabled: autoCommitSpacing
    )
    client.insertText(formattedString, replacementRange: .empty)
    preedit = ""
    hidePalettes()
  }

  private func surroundingTextForCommit(client: IMKTextInput) -> CommitSurroundingText? {
    let range = commitReplacementRange(client: client)
    return surroundingText(client: client, around: range)
  }

  private func surroundingTextForDirectInput(client: IMKTextInput) -> CommitSurroundingText? {
    let range = client.selectedRange()
    return surroundingText(client: client, around: range)
  }

  private func surroundingText(client: IMKTextInput, around range: NSRange) -> CommitSurroundingText? {
    guard range.location != NSNotFound else {
      return nil
    }

    let beforeCursor = clientTextBefore(range.location, client: client)
    let afterCursor = clientTextAfter(range.location + range.length, client: client)
    return CommitSurroundingText(beforeCursor: beforeCursor, afterCursor: afterCursor)
  }

  private func commitReplacementRange(client: IMKTextInput) -> NSRange {
    let markedRange = client.markedRange()
    if markedRange.location != NSNotFound {
      return markedRange
    }

    let selectedRange = client.selectedRange()
    if selectedRange.location != NSNotFound {
      return selectedRange
    }

    return NSRange(location: NSNotFound, length: 0)
  }

  private func clientTextBefore(_ location: Int, client: IMKTextInput) -> String? {
    guard location > 0 else {
      return nil
    }

    let start = max(0, location - 8)
    return attributedText(in: NSRange(location: start, length: location - start), client: client)
  }

  private func clientTextAfter(_ location: Int, client: IMKTextInput) -> String? {
    let documentLength = client.length()
    guard documentLength != NSNotFound, location < documentLength else {
      return nil
    }

    return attributedText(in: NSRange(location: location, length: min(8, documentLength - location)), client: client)
  }

  private func attributedText(in range: NSRange, client: IMKTextInput) -> String? {
    guard range.location != NSNotFound,
          range.length > 0,
          let attributedText = client.attributedSubstring(from: range) else {
      return nil
    }

    let text = (attributedText as CFAttributedString)
    let raw = CFAttributedStringGetString(text)!
    var start = 0
    var end = CFStringGetLength(raw)
    if end > 0, (0xDC00...0xDFFF).contains(CFStringGetCharacterAtIndex(raw, 0)) { start += 1 }
    if end > start, (0xD800...0xDBFF).contains(CFStringGetCharacterAtIndex(raw, end - 1)) { end -= 1 }
    return CFStringCreateWithSubstring(nil, raw, CFRange(location: start, length: end - start)) as String
  }

  private func commitDirectInputIfNeeded(event: NSEvent, text: String?) -> Bool {
    guard preedit.isEmpty,
          let client = client,
          let text = text,
          text.count == 1,
          let scalar = text.unicodeScalars.first,
          scalar.value >= 0x21,
          scalar.value <= 0x7e else {
      return false
    }

    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
      return false
    }

    let autoCommitSpacing: Bool
    if session != 0 && rimeAPI.find_session(session) {
      autoCommitSpacing = rimeAPI.get_option(session, "auto_commit_spacing")
    } else {
      autoCommitSpacing = fallbackAutoCommitSpacingEnabled()
    }
    guard autoCommitSpacing else {
      return false
    }

    let surroundingText = surroundingTextForDirectInput(client: client)
    let formattedString = QiwoInputFormatter.formatCommitText(
      text,
      beforeCursor: surroundingText?.beforeCursor,
      afterCursor: surroundingText?.afterCursor,
      enabled: true
    )
    guard formattedString != text else {
      return false
    }

    client.insertText(formattedString, replacementRange: .empty)
    hidePalettes()
    return true
  }

  private func fallbackAutoCommitSpacingEnabled() -> Bool {
    // autoCommitSpacingEnabled() already walks the whole chain: the remembered
    // var/option/ choice, then input/auto_commit_spacing, then off. The second
    // lookup this used to fall back to was both redundant and signed the wrong
    // way — a nil config (Rime not up yet) means "no saved choice", which must
    // read as off, not on.
    return NSApp.qiwoAppDelegate.config?.autoCommitSpacingEnabled() ?? false
  }

  func show(preedit: String, selRange: NSRange, caretPos: Int) {
    guard let client = client else { return }
    // print("[DEBUG] showPreeditString: '\(preedit)'")
    if self.preedit == preedit && self.caretPos == caretPos && self.selRange == selRange {
      return
    }

    self.preedit = preedit
    self.caretPos = caretPos
    self.selRange = selRange

    // print("[DEBUG] selRange.location = \(selRange.location), selRange.length = \(selRange.length); caretPos = \(caretPos)")
    let start = selRange.location
    let attrString = NSMutableAttributedString(string: preedit)
    if start > 0 {
      let attrs = mark(forStyle: kTSMHiliteConvertedText, at: NSRange(location: 0, length: start))! as! [NSAttributedString.Key: Any]
      attrString.setAttributes(attrs, range: NSRange(location: 0, length: start))
    }
    let remainingRange = NSRange(location: start, length: preedit.utf16.count - start)
    let attrs = mark(forStyle: kTSMHiliteSelectedRawText, at: remainingRange)! as! [NSAttributedString.Key: Any]
    attrString.setAttributes(attrs, range: remainingRange)
    client.setMarkedText(attrString, selectionRange: NSRange(location: caretPos, length: 0), replacementRange: .empty)
  }

  // swiftlint:disable:next function_parameter_count
  func showPanel(preedit: String, selRange: NSRange, caretPos: Int, candidates: [String], comments: [String], labels: [String], highlighted: Int, page: Int, lastPage: Bool) {
    // print("[DEBUG] showPanelWithPreedit:...:")
    guard let client = client else { return }
    var inputPos = NSRect()
    client.attributes(forCharacterIndex: 0, lineHeightRectangle: &inputPos)
    if let panel = NSApp.qiwoAppDelegate.panel {
      panel.position = inputPos
      panel.inputController = self
      panel.update(preedit: preedit, selRange: selRange, caretPos: caretPos, candidates: candidates, comments: comments, labels: labels,
                   highlighted: highlighted, page: page, lastPage: lastPage, update: true)
    }
  }
}

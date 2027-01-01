import Carbon
import SwiftUI

@main struct Shici: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  var body: some Scene { Settings { EmptyView() } }
}
class Panel: NSPanel {
  var onHide: (() -> Void)?
  override func orderOut(_ sender: Any?) {
    onHide?()
    super.orderOut(sender)
  }
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}
@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let state = Store(), panel = Panel(),
    bubble = SelectionPanel(
      contentRect: NSRect(origin: .zero, size: PickAnchor.size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  var item: NSStatusItem!, hot: EventHotKeyRef?, monitors = [Any](), start: NSPoint?, selected = ""
  var generation = 0
  var sourcePID: pid_t = 0
  var sourcePoint = CGPoint.zero
  var sourceDragStart: CGPoint?
  var doubleClick = false
  var holdTask: DispatchWorkItem?
  var didHold = false
  var pendingLookup = false
  var popupStore: Store?
  let popup = SelectionPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  let selectionQueue = DispatchQueue(label: "app.local.shici.selection", qos: .userInitiated)
  func applicationDidFinishLaunching(_ notification: Notification) {
    prefs.register(defaults: ["longPress": true, "holdSeconds": 0.6])
    popup.isOpaque = false
    popup.backgroundColor = .clear
    popup.hasShadow = true
    popup.hidesOnDeactivate = false
    popup.level = .popUpMenu
    popup.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    if let m = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .keyDown],
      handler: { [weak self] e in
        if let self, self.popup.isVisible,
          e.window !== self.popup || (e.type == .keyDown && e.keyCode == 53)
        {
          self.dismissPopup()
        }
        return e
      })
    {
      monitors.append(m)
    }
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(
      systemSymbolName: "book.closed.fill", accessibilityDescription: "拾词")
    item.button?.target = self
    item.button?.action = #selector(toggle)
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    panel.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.title = "拾词"
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.minSize = NSSize(width: 540, height: 350)
    panel.level = .floating
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.isMovableByWindowBackground = true
    panel.hidesOnDeactivate = false
    panel.delegate = self
    let host = NSHostingView(rootView: Home(s: state).ignoresSafeArea())
    host.sizingOptions = []
    panel.contentView = host
    panel.setContentSize(.init(width: 660, height: 490))
    panel.center()
    panel.setFrameAutosaveName("ShiciReader")
    bubble.level = .popUpMenu
    bubble.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    bubble.backgroundColor = .clear
    bubble.isOpaque = false
    bubble.hasShadow = false
    let button = TranslateButton(title: "", target: self, action: #selector(translateSelection))
    button.isBordered = false
    button.setAccessibilityLabel("拾取并翻译选中文字")
    button.toolTip = "拾取并翻译选中文字"
    bubble.contentView = button
    bubble.setContentSize(PickAnchor.size)
    bubble.hidesOnDeactivate = false
    panel.onHide = { [weak self] in if self?.state.recording == true { self?.state.resetAudio() } }
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, context in
        guard let context else { return noErr }
        let d = Unmanaged<Delegate>.fromOpaque(context).takeUnretainedValue()
        Task { @MainActor in d.summon() }
        return noErr
      }, 1,
      [
        EventTypeSpec(
          eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      ], Unmanaged.passUnretained(self).toOpaque(), nil)
    if RegisterEventHotKey(
      UInt32(kVK_ANSI_D), UInt32(shiftKey | cmdKey), EventHotKeyID(signature: 1_234_567, id: 1),
      GetApplicationEventTarget(), 0, &hot) != noErr
    {
      fputs("Shici hotkey registration failed: Shift-Command-D\n", stderr)
      state.warning = "⇧⌘D已被占用，请使用菜单栏图标。"
    }
    let pb = NSPasteboard.general
    state.count = pb.changeCount
    Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.state.observeCopy() }
    }
    if let m = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .scrollWheel],
      handler: { [weak self] event in self?.mouse(event) })
    {
      monitors.append(m)
    }
    fputs(
      "Shici selection: enabled=\(prefs.bool(forKey:"selection")) trusted=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess()) monitor=\(!monitors.isEmpty)\n",
      stderr)
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        let allowed = AXIsProcessTrusted()
        if self.state.selectionTrusted != allowed { self.state.selectionTrusted = allowed }
      }
    }
    Updates.shared.periodic()
    Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
      Task { @MainActor in Updates.shared.periodic() }
    }
    show()
  }
  func applicationWillTerminate(_ notification: Notification) { state.resetAudio() }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender.orderOut(nil)
    return false
  }
  func windowDidResignKey(_ notification: Notification) {
    if !panel.isMiniaturized && !state.pinned && !state.settings && !state.busy
      && !state.downloading
    {
      panel.orderOut(nil)
    }
  }
  @objc func toggle() {
    if NSApp.currentEvent?.type == .rightMouseUp && !state.busy {
      state.settings = true
      show()
    } else if panel.isVisible && panel.isKeyWindow {
      panel.orderOut(nil)
    } else {
      summon()
    }
  }
  func show() {
    generation += 1
    selected = ""
    dismissPopup()
    bubble.orderOut(nil)
    NSApp.activate(ignoringOtherApps: true)
    if panel.isMiniaturized { panel.deminiaturize(nil) }
    panel.makeKeyAndOrderFront(nil)
    state.focus += 1
  }
  func summon() {
    state.settings = false
    if let text = state.recent() { state.lookup(text) } else { state.input = "" }
    show()
  }
  func mouse(_ event: NSEvent) {
    // Use the event's original location rather than a later, possibly drifted cursor.
    let pos: CGPoint
    if let point = event.cgEvent?.location, let top = NSScreen.screens.first?.frame.maxY {
      pos = CGPoint(x: point.x, y: top - point.y)
    } else {
      pos = NSEvent.mouseLocation
    }
    if event.type == .scrollWheel {
      if !didHold && (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0) {
        generation += 1
        selected = ""
        bubble.orderOut(nil)
      }
      if popup.isVisible && popup.frame.contains(pos) { return }
      if popup.isVisible || holdTask != nil || pendingLookup { dismissPopup() }
      return
    }
    if event.type == .leftMouseDragged {
      if let start, !PressLookup.stationary(start, pos) {
        if didHold {
          dismissPopup()
          didHold = false
        }
        holdTask?.cancel()
        holdTask = nil
      }
      return
    }
    if event.type != .leftMouseUp {
      dismissPopup()
      didHold = false
      generation += 1
      selected = ""
      bubble.orderOut(nil)
      start = event.type == .leftMouseDown ? pos : nil
      doubleClick = event.clickCount >= 2
      if start != nil && !doubleClick && prefs.bool(forKey: "longPress") && !state.busy
        && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
      {
        schedulePress(pos)
      }
      return
    }
    defer {
      start = nil
      doubleClick = false
    }
    holdTask?.cancel()
    holdTask = nil
    if didHold {
      defer { didHold = false }
      guard let start, !PressLookup.stationary(start, pos) else { return }
      dismissPopup()
    }
    guard prefs.bool(forKey: "selection"), !state.busy, AXIsProcessTrusted(),
      SelectionReader.gesture(start: start, end: pos, clicks: doubleClick ? 2 : event.clickCount),
      let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
      pid != ProcessInfo.processInfo.processIdentifier,
      let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(pos) })
    else { return }
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    if let start, SelectionReader.gesture(start: start, end: pos, clicks: 1) {
      sourceDragStart = CGPoint(x: start.x, y: top - start.y)
    } else {
      sourceDragStart = nil
    }
    sourcePID = pid
    sourcePoint = CGPoint(x: pos.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - pos.y)
    let stamp = generation
    let fallback = PickAnchor.origin(
      selection: nil, start: start, end: pos, screen: screen.visibleFrame)
    bubble.setFrameOrigin(fallback)
    // A gesture schedules a read, never a blind display of the pickup icon.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.075) { [weak self] in
      guard let self, self.generation == stamp else { return }
      self.resolve(stamp: stamp, clicked: false)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
      guard let self, self.generation == stamp else { return }
      self.generation += 1
      self.bubble.orderOut(nil)
      self.selected = ""
    }
  }
  func resolve(stamp: Int, clicked: Bool, retry: Bool = true) {
    let pid = sourcePID
    let point = sourcePoint
    let dragStart = sourceDragStart
    let chromium = isChromium(pid)
    selectionQueue.async { [weak self] in
      let result = SelectionReader.read(
        pid: pid, point: point, dragStart: dragStart, chromium: chromium)
      Task { @MainActor [weak self] in
        guard let self, self.generation == stamp, prefs.bool(forKey: "selection") else { return }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, !self.state.busy
        else { return }
        let allowCopy = prefs.object(forKey: "copyFallback") as? Bool ?? true
        if !result.showIcon(at: point, allowCopy: allowCopy, dragStart: dragStart) {
          if !clicked, retry, case .unavailable = result {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
              guard let self, self.generation == stamp else { return }
              self.resolve(stamp: stamp, clicked: false, retry: false)
            }
          }
          return
        }
        let box: CGRect?
        switch result {
        case .text(let text, let rect):
          self.selected = text
          box = rect
        case .rangeOnly(let rect): box = rect
        default: return
        }
        if !clicked {
          if let box, let top = NSScreen.screens.first?.frame.maxY {
            let end = CGPoint(x: point.x, y: top - point.y)
            let rect = CGRect(x: box.minX, y: top - box.maxY, width: box.width, height: box.height)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(end) }) {
              self.bubble.setFrameOrigin(
                PickAnchor.origin(
                  selection: rect, start: nil, end: end, screen: screen.visibleFrame))
            }
          }
          self.bubble.orderFrontRegardless()
          return
        }
        if case .rangeOnly = result, allowCopy {
          let copied = await SelectionCopy.capture(pid: pid, store: self.state) {
            self.generation == stamp
          }
          guard self.generation == stamp else { return }
          self.selected = copied ?? ""
        }
        self.finishSelection()
      }
    }
  }
  func finishSelection() {
    generation += 1
    state.selectionTrusted = AXIsProcessTrusted()
    state.settings = !state.selectionTrusted
    if !selected.isEmpty {
      state.lookup(selected)
    } else if state.selectionTrusted {
      state.input = ""
      state.warning = "没能读取选区。请在原应用复制文字后按 ⇧⌘D。"
    }
    selected = ""
    show()
  }
  @objc func translateSelection() {
    bubble.orderOut(nil)
    if !AXIsProcessTrusted() {
      state.selectionTrusted = false
      state.settings = true
      show()
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
      return
    }
    generation += 1
    if !selected.isEmpty {
      finishSelection()
      return
    }
    resolve(stamp: generation, clicked: true)
  }
}

extension Delegate {
  func dismissPopup() {
    holdTask?.cancel()
    holdTask = nil
    if didHold || popupStore != nil || pendingLookup { generation += 1 }
    pendingLookup = false
    popupStore?.job?.cancel()
    popupStore?.ai?.cancel()
    popupStore?.resetAudio()
    popupStore = nil
    popup.orderOut(nil)
    popup.contentView = nil
  }
  func isChromium(_ pid: pid_t) -> Bool {
    let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
    return [
      "com.brave.Browser", "com.google.Chrome", "com.microsoft.edgemac",
      "company.thebrowser.Browser", "com.openai.codex",
    ].contains(id)
  }
  func schedulePress(_ pos: CGPoint) {
    let stamp = generation
    let task = DispatchWorkItem { [weak self] in
      guard let self, self.generation == stamp, self.holdTask != nil, self.start != nil,
        NSEvent.pressedMouseButtons & 1 != 0, PressLookup.stationary(pos, NSEvent.mouseLocation),
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
        pid != ProcessInfo.processInfo.processIdentifier
      else { return }
      self.didHold = true
      self.pendingLookup = true
      let pt = CGPoint(x: pos.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - pos.y)
      guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pos) }) else { return }
      let bounds = CGRect(
        x: screen.frame.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.frame.maxY,
        width: screen.frame.width, height: screen.frame.height)
      let chromium = self.isChromium(pid)
      self.selectionQueue.async { [weak self] in
        let hit = PressLookup.word(pid: pid, point: pt, chromium: chromium)
        Task { @MainActor [weak self] in
          guard let self, self.generation == stamp,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
          else { return }
          var word: String?
          var hint: String?
          switch hit {
          case .found(let text): word = text
          case .blocked: if AXIsProcessTrusted() { return }
          case .uncertain, .missing:
            if case .uncertain(let fallback) = hit { word = fallback }
            if prefs.bool(forKey: "pointOCR") && CGPreflightScreenCaptureAccess() {
              let recognized = await PointOCR.read(at: pt, screen: bounds)
              if let recognized { word = recognized }
              guard self.generation == stamp,
                NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
              else { return }
            } else {
              hint =
                prefs.bool(forKey: "pointOCR")
                ? "本机 OCR 需要屏幕录制权限。点击齿轮查看授权入口，授权后请重新打开拾词。"
                : "网页未提供指针下的文字。点击右上角齿轮，开启「长按取词失败时使用本机 OCR」。"
            }
          }
          self.pendingLookup = false
          self.presentPopup(pos, word: word, hint: hint)
        }
      }
    }
    holdTask = task
    DispatchQueue.main.asyncAfter(
      deadline: .now() + PressLookup.duration(prefs.double(forKey: "holdSeconds")), execute: task)
  }
  func presentPopup(_ pos: CGPoint, word: String?, hint: String?) {
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pos) }) else { return }
    let store = Store()
    popupStore = store
    let message: String
    if let word {
      store.lookup(word)
      message = ""
    } else {
      message =
        AXIsProcessTrusted()
        ? (hint ?? "未识别到单词。请将指针放在单词中间重试，或选中文字后点击拾词图标。") : "请在「系统设置 → 隐私与安全性 → 辅助功能」中允许拾词读取指针下的文字。"
    }
    var (frame, above, tip) = PressLookup.placement(pos, screen.visibleFrame)
    if word == nil {
      if above { frame.origin.y = frame.maxY - 140 }
      frame.size.height = 140
    }
    let view = PressReader(
      s: store, above: above, tip: tip, message: message,
      open: { [weak self] in
        guard let self else { return }
        self.state.settings = word == nil
        if let word { self.state.lookup(word) }
        self.show()
      }, close: { [weak self] in self?.dismissPopup() })
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    popup.contentView = host
    popup.setFrame(frame, display: true)
    popup.orderFrontRegardless()
    popup.invalidateShadow()
  }
}

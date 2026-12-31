import AppKit
import Carbon

final class SelectionPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

final class TranslateButton: NSButton {
  override var isFlipped: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
  private static let artwork = Bundle.main.url(forResource: "PickHand", withExtension: "png")
    .flatMap { NSImage(contentsOf: $0) }

  override func draw(_ dirtyRect: NSRect) {
    let width: CGFloat = isHighlighted ? 36 : 40
    let height = width * 276 / 432
    let target = NSRect(x: (bounds.width - width) / 2, y: 1,
                        width: width, height: height)
    Self.artwork?.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high.rawValue])
  }
}

enum PickAnchor {
  static let size = CGSize(width: 40, height: 30)
  static func origin(selection: CGRect?, start: CGPoint?, end: CGPoint, screen: CGRect) -> CGPoint {
    let right = selection?.maxX ?? max(start?.x ?? end.x, end.x)
    let top = selection?.maxY ?? (max(start?.y ?? end.y, end.y) + 10)
    let bottom = selection?.minY ?? (min(start?.y ?? end.y, end.y) - 10)
    // The orange letter, rather than the centre of the window, touches the corner.
    let x = min(screen.maxX - size.width, max(screen.minX, right - 15))
    let y = top + size.height > screen.maxY ? bottom - size.height : top - 2
    return CGPoint(x: x.rounded(), y: max(screen.minY, min(y, screen.maxY - size.height)).rounded())
  }
}

enum SelectionReader {
  static func gesture(start: CGPoint?, end: CGPoint, clicks: Int) -> Bool {
    if clicks >= 2 { return true }
    guard let start else { return false }
    return hypot(start.x - end.x, start.y - end.y) >= 3
  }
  enum Result { case text(String, CGRect?), unavailable, blocked }
  static func read(pid: pid_t, point: CGPoint) -> Result {
    guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return .blocked }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.18)
    func get(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
      var value: CFTypeRef?
      AXUIElementCopyAttributeValue(node, name as CFString, &value)
      return value
    }
    func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
      guard let obj = get(node, name), CFGetTypeID(obj) == AXUIElementGetTypeID() else {
        return nil
      }
      return (obj as! AXUIElement)
    }
    var hit: AXUIElement?
    AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
    var visited = [AXUIElement]()
    for root in [element(app, kAXFocusedUIElementAttribute), hit] {
      var current = root
      for _ in 0..<5 {
        guard let node = current, !visited.contains(where: { CFEqual($0, node) }) else { break }
        visited.append(node)
        guard get(node, kAXSubroleAttribute) as? String != "AXSecureTextField" else {
          return .blocked
        }
        var text = (get(node, kAXSelectedTextAttribute) as? String).flatMap(Store.valid)
        func bounds(_ key: String, _ param: CFTypeRef) -> CGRect? {
          var raw: CFTypeRef?
          AXUIElementCopyParameterizedAttributeValue(node, key as CFString, param, &raw)
          var box = CGRect.zero
          guard let raw, CFGetTypeID(raw) == AXValueGetTypeID(),
            AXValueGetValue(raw as! AXValue, .cgRect, &box), !box.isEmpty, box.maxX.isFinite,
            box.maxY.isFinite, box.insetBy(dx: -35, dy: -24).contains(point)
          else { return nil }
          return box
        }
        if let value = get(node, kAXSelectedTextRangeAttribute),
          CFGetTypeID(value) == AXValueGetTypeID()
        {
          let rangeValue = value as! AXValue
          var range = CFRange()
          if AXValueGetValue(rangeValue, .cfRange, &range), range.length > 0, range.length <= 8000 {
            if text == nil {
              var raw: CFTypeRef?
              AXUIElementCopyParameterizedAttributeValue(
                node, kAXStringForRangeParameterizedAttribute as CFString, rangeValue, &raw)
              text = (raw as? String).flatMap(Store.valid)
            }
            if let text, let box = bounds(kAXBoundsForRangeParameterizedAttribute, rangeValue) {
              return .text(text, box)
            }
          }
        }
        if let text {
          let box = get(node, "AXSelectedTextMarkerRange").flatMap {
            bounds("AXBoundsForTextMarkerRange", $0)
          }
          return .text(text, box)
        }
        current = element(node, kAXParentAttribute)
      }
    }
    return .unavailable
  }
}

// Snapshot all representations before a user-initiated Copy. Never clear the board to probe it.
@MainActor struct SelectionCopy {
  let board: NSPasteboard
  let previous: Int
  private let items: [NSPasteboardItem]
  static func sensitive(_ types: [NSPasteboard.PasteboardType]) -> Bool {
    types.contains {
      $0.rawValue.contains("ConcealedType") || $0.rawValue.contains("TransientType")
        || $0.rawValue.contains("AutoGeneratedType")
    }
  }
  init?(_ board: NSPasteboard) {
    self.board = board
    previous = board.changeCount
    guard !Self.sensitive(board.types ?? []) else { return nil }
    var saved = [NSPasteboardItem]()
    var bytes = 0
    for item in board.pasteboardItems ?? [] {
      let copy = NSPasteboardItem()
      guard !item.types.isEmpty, !Self.sensitive(item.types) else { return nil }
      for type in item.types {
        guard let data = item.data(forType: type) else { return nil }
        bytes += data.count
        guard bytes <= 16 * 1024 * 1024, copy.setData(data, forType: type) else { return nil }
      }
      saved.append(copy)
    }
    guard board.changeCount == previous, !saved.isEmpty || (board.types ?? []).isEmpty else {
      return nil
    }
    items = saved
  }
  func finish(at revision: Int) -> String? {
    guard revision != previous, board.changeCount == revision, !Self.sensitive(board.types ?? [])
    else { return nil }
    let text = board.types?.contains(.fileURL) == true ? nil : board.string(forType: .string)
    guard board.changeCount == revision else { return nil }
    board.clearContents()
    if !items.isEmpty { board.writeObjects(items) }
    return text.flatMap(Store.valid)
  }
  static func capture(pid: pid_t, store: Store, active: () -> Bool) async -> String? {
    let board = NSPasteboard.general
    guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
      let down = CGEvent(
        keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false),
      let snapshot = SelectionCopy(board), active(),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    else { return nil }
    store.observeCopy()
    let originalDate = store.changed
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.postToPid(pid)
    up.postToPid(pid)
    for _ in 0..<40 {
      try? await Task.sleep(for: .milliseconds(20))
      guard active(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
        return nil
      }
      let revision = board.changeCount
      if revision != snapshot.previous {
        try? await Task.sleep(for: .milliseconds(30))
        guard active(), board.changeCount == revision else { return nil }
        let result = snapshot.finish(at: revision)
        store.count = board.changeCount
        store.changed = originalDate
        return result
      }
    }
    return nil
  }
}

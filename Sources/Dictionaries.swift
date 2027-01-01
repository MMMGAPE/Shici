import CoreServices
import SwiftUI

enum DictionaryOrder {
  static let titles = ["本机", "牛津高阶", "有道词典", "LLM"]
  static func normalized(_ ids: [Int]) -> [Int] {
    var seen = Set<Int>()
    return (ids + Array(titles.indices)).filter {
      titles.indices.contains($0) && seen.insert($0).inserted
    }
  }
}

struct LocalBook: Identifiable {
  let id: String
  let name: String
  let dictionary: DCSDictionary
  static let bilingual = "com.apple.dictionary.zh_CN-en.OCD"
  static let american = "com.apple.dictionary.NOAD"
  static let british = "com.apple.dictionary.ODE"
  private static let priority = [
    bilingual, american, british, "com.apple.dictionary.zh_TW-en.DrEye",
    "com.apple.dictionary.zh_CN.SDCC",
  ]
  var label: String {
    switch id {
    case Self.bilingual, "com.apple.dictionary.zh_TW-en.DrEye": return "英汉 · " + name
    case Self.american: return "英英 · 新牛津美语词典"
    case Self.british: return "英英 · 牛津英语词典"
    default: return name
    }
  }
  // macOS publishes lookup but not enumeration. Resolve optional services at runtime;
  // if unavailable, the normal DCSCopyTextDefinition(nil, ...) path still works.
  static func installed() -> [LocalBook] {
    typealias Enumerate = @convention(c) () -> Unmanaged<CFTypeRef>?
    typealias Attribute = @convention(c) (DCSDictionary) -> Unmanaged<CFTypeRef>?
    guard let handle = dlopen(nil, RTLD_NOW) else { return [] }
    defer { dlclose(handle) }
    guard let available = dlsym(handle, "DCSCopyAvailableDictionaries"),
      let raw = unsafeBitCast(available, to: Enumerate.self)()?.takeRetainedValue(),
      CFGetTypeID(raw) == CFSetGetTypeID()
    else { return [] }
    let set = unsafeBitCast(raw, to: CFSet.self)
    var values = [UnsafeRawPointer?](repeating: nil, count: CFSetGetCount(set))
    CFSetGetValues(set, &values)
    var seen = Set<String>()
    return withExtendedLifetime(set) {
      values.compactMap { ptr -> LocalBook? in
        guard let ptr else { return nil }
        let book = Unmanaged<DCSDictionary>.fromOpaque(ptr).takeUnretainedValue()
        func get(_ key: String) -> CFTypeRef? {
          guard let symbol = dlsym(handle, key) else { return nil }
          return unsafeBitCast(symbol, to: Attribute.self)(book)?.takeUnretainedValue()
        }
        guard let id = get("DCSDictionaryGetIdentifier") as? String, !id.isEmpty,
          let name = get("DCSDictionaryGetName") as? String, !name.isEmpty,
          let url = get("DCSDictionaryGetURL") as? URL, url.isFileURL,
          FileManager.default.fileExists(atPath: url.path), seen.insert(id).inserted
        else { return nil }
        return LocalBook(id: id, name: name, dictionary: book)
      }
    }.sorted { a, b in
      let l = priority.firstIndex(of: a.id) ?? Int.max
      let r = priority.firstIndex(of: b.id) ?? Int.max
      return l == r ? a.name.localizedStandardCompare(b.name) == .orderedAscending : l < r
    }
  }
}

@MainActor final class DictionaryPreferences: ObservableObject {
  static let shared = DictionaryPreferences(defaults: .standard)
  private let defaults: UserDefaults
  @Published private(set) var order: [Int]
  @Published private(set) var books: [LocalBook]
  @Published private(set) var bookID: String
  var book: LocalBook? { books.first { $0.id == bookID } }
  var first: Int { order[0] }
  init(defaults: UserDefaults) {
    self.defaults = defaults
    order = DictionaryOrder.normalized(defaults.array(forKey: "sourceOrder") as? [Int] ?? [])
    books = LocalBook.installed()
    bookID = defaults.string(forKey: "localBook") ?? ""
  }
  func refresh() { books = LocalBook.installed() }
  func use(_ id: String) {
    bookID = id
    defaults.set(id, forKey: "localBook")
  }
  func move(_ id: Int, to destination: Int) {
    guard let from = order.firstIndex(of: id), order.indices.contains(destination) else { return }
    var next = order
    next.remove(at: from)
    next.insert(id, at: destination)
    order = next
    defaults.set(next, forKey: "sourceOrder")
  }
}

struct LocalBookPicker: View {
  @ObservedObject var store: Store
  @ObservedObject var choices = DictionaryPreferences.shared
  var body: some View {
    Picker(
      "本机词典",
      selection: Binding(
        get: { choices.bookID },
        set: { id in
          choices.use(id)
          store.refreshLocal()
        })
    ) {
      Text("跟随系统顺序").tag("")
      if !choices.bookID.isEmpty && choices.book == nil {
        Text("原词典不可用 · 使用系统顺序").tag(choices.bookID)
      }
      Divider()
      ForEach(choices.books) { book in Text(book.label).tag(book.id) }
    }.pickerStyle(.menu).disabled(store.busy || store.downloading)
  }
}

// An AppKit hit surface keeps dragging a row from moving the floating panel.
final class DictionaryDragSurface: NSView {
  static let rowHeight: CGFloat = 36
  var count = 0
  var preview: (Int, CGFloat) -> Void = { _, _ in }
  var finish: (Int, Int) -> Void = { _, _ in }
  private var origin: CGPoint?
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    guard bounds.contains(point) else { return }
    origin = point
    NSCursor.closedHand.push()
  }
  private func position(_ event: NSEvent) -> (Int, CGFloat)? {
    guard let origin, count > 0 else { return nil }
    let row = Int(origin.y / Self.rowHeight)
    guard row < count else { return nil }
    let dy = convert(event.locationInWindow, from: nil).y - origin.y
    return (
      row, min(CGFloat(count - 1 - row) * Self.rowHeight, max(-CGFloat(row) * Self.rowHeight, dy))
    )
  }
  override func mouseDragged(with event: NSEvent) {
    guard let (row, dy) = position(event) else { return }
    preview(row, dy)
  }
  override func mouseUp(with event: NSEvent) {
    guard let (row, dy) = position(event) else { return }
    origin = nil
    NSCursor.pop()
    finish(row, row + Int((dy / Self.rowHeight).rounded()))
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil, origin != nil {
      origin = nil
      NSCursor.pop()
    }
    super.viewWillMove(toWindow: newWindow)
  }
}

private struct DragLayer: NSViewRepresentable {
  let count: Int
  let preview: (Int, CGFloat) -> Void
  let finish: (Int, Int) -> Void
  func makeNSView(context: Context) -> DictionaryDragSurface { DictionaryDragSurface() }
  func updateNSView(_ view: DictionaryDragSurface, context: Context) {
    view.count = count
    view.preview = preview
    view.finish = finish
  }
}
private final class DragPreview: ObservableObject {
  @Published var row: Int?
  @Published var distance: CGFloat = 0
}
private struct SourceRows: View {
  @ObservedObject var choices: DictionaryPreferences
  @ObservedObject var store: Store
  @StateObject private var drag = DragPreview()
  private var height: CGFloat { DictionaryDragSurface.rowHeight }
  private func slot(_ index: Int) -> Int {
    guard let from = drag.row else { return index }
    let to = from + Int((drag.distance / height).rounded())
    if index == from { return to }
    if index > from && index <= to { return index - 1 }
    if index < from && index >= to { return index + 1 }
    return index
  }
  var body: some View {
    ZStack(alignment: .topLeading) {
      ForEach(choices.order, id: \.self) { id in
        let index = choices.order.firstIndex(of: id) ?? 0
        let active = drag.row == index
        let place = slot(index)
        HStack(spacing: 12) {
          Image(systemName: "line.3.horizontal").foregroundStyle(
            active ? Color.accentColor : Color.secondary)
          Text(DictionaryOrder.titles[id])
          Spacer()
          if place == 0 { Text("默认").foregroundStyle(Color.accentColor).fontWeight(.medium) }
        }
        .padding(.horizontal, 9).frame(height: height)
        .background {
          if active {
            RoundedRectangle(cornerRadius: 8).fill(.background).shadow(
              color: .black.opacity(0.17), radius: 4, y: 2)
          }
        }
        .offset(y: active ? CGFloat(index) * height + drag.distance : CGFloat(place) * height)
        .animation(active ? nil : .easeOut(duration: 0.14), value: place)
        .zIndex(active ? 1 : 0)
      }
    }.frame(height: height * CGFloat(choices.order.count), alignment: .top)
      .overlay {
        DragLayer(
          count: choices.order.count,
          preview: { row, dy in
            drag.row = row
            drag.distance = dy
          },
          finish: { from, to in
            let id = choices.order[from]
            drag.row = nil
            drag.distance = 0
            if from != to {
              choices.move(id, to: to)
              if store.word.isEmpty { store.tab = choices.first }
            }
          })
      }
  }
}

struct DictionarySection: View {
  @ObservedObject var store: Store
  @ObservedObject var choices = DictionaryPreferences.shared
  var body: some View {
    Section("拖动调整词典顺序 · 第一项为默认词典") {
      SourceRows(choices: choices, store: store)
      Text("主窗口和长按气泡共用顺序。将牛津或有道排第一时，新查询（含剪贴板、划词和长按）会自动发送至该网站。LLM 仍需手动发送。")
        .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
      LocalBookPicker(store: store)
      HStack {
        Button("管理系统词典…") {
          if let app = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.Dictionary")
          {
            NSWorkspace.shared.open(app)
          }
        }
        Button("刷新列表") {
          choices.refresh()
          store.refreshLocal()
        }
      }
    }
  }
}

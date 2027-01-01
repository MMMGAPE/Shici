import SwiftUI

@main struct Smoke {
  @MainActor static func main() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    precondition(SelectionReader.gesture(start: .zero, end: CGPoint(x: 25, y: 1), clicks: 1))
    precondition(SelectionReader.gesture(start: .zero, end: .zero, clicks: 2))
    precondition(!SelectionReader.gesture(start: .zero, end: .zero, clicks: 1))
    let point = CGPoint(x: 40, y: 50)
    let rect = CGRect(x: 20, y: 40, width: 50, height: 20)
    for result: SelectionReader.Result in [
      .unavailable, .blocked, .text("   ", nil),
      .text("old", CGRect(x: 0, y: 0, width: 10, height: 10)), .rangeOnly(.zero),
    ] {
      precondition(!result.showIcon(at: point, allowCopy: true))
    }
    precondition(SelectionReader.Result.text("APP", rect).showIcon(at: point, allowCopy: false))
    precondition(!SelectionReader.Result.rangeOnly(rect).showIcon(at: point, allowCopy: false))
    precondition(SelectionReader.Result.rangeOnly(rect).showIcon(at: point, allowCopy: true))
    // A release beyond the word is still a selection if the drag began inside it.
    let dragEnd = CGPoint(x: 98, y: 52)
    let wordSelection = SelectionReader.Result.text("APP", rect)
    precondition(wordSelection.showIcon(at: dragEnd, allowCopy: false, dragStart: point))
    precondition(!wordSelection.showIcon(at: dragEnd, allowCopy: false))
    precondition(
      wordSelection.showIcon(at: CGPoint(x: 2, y: 48), allowCopy: false, dragStart: point))
    precondition(
      !wordSelection.showIcon(
        at: CGPoint(x: 300, y: 200), allowCopy: true, dragStart: CGPoint(x: 203, y: 201)))
    precondition(
      SelectionReader.Result.rangeOnly(nil).showIcon(at: dragEnd, allowCopy: true, dragStart: point)
    )
    precondition(!SelectionReader.Result.rangeOnly(nil).showIcon(at: dragEnd, allowCopy: true))
    precondition(
      !SelectionReader.Result.rangeOnly(nil).showIcon(
        at: dragEnd, allowCopy: false, dragStart: point))
    precondition(
      !SelectionReader.Result.unavailable.showIcon(at: dragEnd, allowCopy: true, dragStart: point))
    precondition(
      !SelectionReader.Result.blocked.showIcon(at: dragEnd, allowCopy: true, dragStart: point))
    let releaseData = Data(
      #"{"tag_name":"v1.0.10","draft":false,"prerelease":false,"assets":[{"name":"Shici-1.0.10-universal.dmg","size":512,"digest":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","browser_download_url":"https://github.com/MMMGAPE/Shici/releases/download/v1.0.10/Shici-1.0.10-universal.dmg"}]}"#
        .utf8)
    let newer = try MacRelease.parse(releaseData, current: "1.0.9")
    let same = try MacRelease.parse(releaseData, current: "1.0.10")
    let older = try MacRelease.parse(releaseData, current: "1.1.0")
    precondition(newer?.version == "1.0.10" && same == nil && older == nil)
    // Isolated pasteboard: do not touch the user's clipboard during tests.
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("original", forType: .string)
    let saved = SelectionCopy(board)!
    precondition(saved.finish(at: board.changeCount) == nil)
    board.clearContents()
    board.setString("  beautiful ", forType: .string)
    precondition(saved.finish(at: board.changeCount) == "beautiful")
    precondition(board.string(forType: .string) == "original")
    let next = SelectionCopy(board)!
    board.clearContents()
    board.setString("first", forType: .string)
    let old = board.changeCount
    board.clearContents()
    board.setString("newer", forType: .string)
    precondition(next.finish(at: old) == nil && board.string(forType: .string) == "newer")
    board.clearContents()
    board.setString("1", forType: .init("org.nspasteboard.ConcealedType"))
    precondition(SelectionCopy(board) == nil)
    precondition(PressLookup.token("an average number", at: 5) == "average")
    precondition(PressLookup.token("well-known", at: 4) == "well-known")
    precondition(PressLookup.token("two words", at: 3) == nil)
    precondition(!PressLookup.stationary(.zero, CGPoint(x: 6, y: 0)))
    precondition(PressLookup.duration(0) == 0.3 && PressLookup.duration(5) == 2)
    for point in [CGPoint(x: 1, y: 4), CGPoint(x: 998, y: 798)] {
      let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
      let (frame, above, _) = PressLookup.placement(point, screen)
      precondition(screen.contains(frame) && above == (point.y > 400))
    }
    let endCandidates = PressLookup.candidates("the average", at: 11)
    precondition(
      endCandidates.first?.0 == "average"
        && endCandidates.first?.1 == NSRange(location: 4, length: 7))
    precondition(PressLookup.candidates("😀 average test", at: 4).first?.1.location == 3)
    precondition(
      !PressLookup.contains(
        CGPoint(x: 90, y: 10), box: CGRect(x: 0, y: 0, width: 50, height: 16), word: "average"))
    let display = CGRect(x: 0, y: 0, width: 800, height: 600)
    let anchor = PickAnchor.origin(
      selection: CGRect(x: 100, y: 100, width: 50, height: 20), start: nil,
      end: CGPoint(x: 105, y: 110), screen: display)
    precondition(anchor == CGPoint(x: 135, y: 118))
    let reverse = PickAnchor.origin(
      selection: nil, start: CGPoint(x: 150, y: 110), end: CGPoint(x: 100, y: 110), screen: display)
    precondition(reverse == anchor)
    let edge = PickAnchor.origin(
      selection: CGRect(x: 740, y: 577, width: 58, height: 18), start: nil, end: .zero,
      screen: display)
    precondition(
      display.contains(CGRect(origin: edge, size: PickAnchor.size))
        && edge.y + PickAnchor.size.height <= 577)
    for (input, expected) in [
      ("https://example.org", "https://example.org/v1/chat/completions"),
      (" https://example.org/v1/\n", "https://example.org/v1/chat/completions"),
      ("https://example.org/v1", "https://example.org/v1/chat/completions"),
      ("https://example.org/api/v1?x=a%2Fb", "https://example.org/api/v1/chat/completions?x=a%2Fb"),
      ("https://example.org/chat/completions", "https://example.org/chat/completions"),
      ("https://example.org/custom/", "https://example.org/custom/"),
      ("http://localhost:11434/v1", "http://localhost:11434/v1/chat/completions"),
    ] {
      let resolved = try ChatEndpoint.resolve(input)
      let repeated = try ChatEndpoint.resolve(resolved.absoluteString)
      precondition(resolved.absoluteString == expected && resolved == repeated)
    }
    precondition((try? ChatEndpoint.resolve("http://example.org/v1")) == nil)
    let fixture = """
      <html><body><a>Ad</a><div class="entry"><h1 class="headword">sample</h1>
      <ol><li class="sense"><span class="sensetop"><span class="def">A <b>test</b></span></span>
      <ul class="examples"><li>First</li></ul>
      <div class="collapse"><span class="unbox" unbox="extra_examples"><span class="box_title">Extra Examples</span></span><ul class="examples"><li>Second</li></ul></div>
      <div class="unbox" unbox="snippet"><ul class="examples"><li>Noise</li></ul></div></li></ol>
      <div unbox="wordorigin"><span class="body">Origin</span></div>
      <div class="idioms"><div class="sense"><span class="def">Other</span></div></div>
      </div></body></html>
      """
    let parsed = try OxfordEntry(html: Data(fixture.utf8))
    precondition(parsed.senses[0].mainCount == 1)
    precondition(parsed.senses.count == 1 && parsed.senses[0].definition == "A test")
    precondition(
      parsed.senses[0].examples.map { String($0.characters) } == ["First", "Second"]
        && parsed.origin == "Origin")
    let concise = """
      <html><body><div class="word-head"><div class="title">test</div>
      <div class="per-phone"><span>英</span><span class="phonetic">/test/</span></div></div>
      <div class="dict-book"><div class="simple dict-module"><ul class="basic">
      <li><span class="pos">n.</span><span class="trans">测试</span></li></ul>
      <span class="exam_type-value">高中</span></div>
      <div class="collins"><ul class="basic"><li><span class="trans">排除</span></li></ul></div></div>
      <script>type:"A",word:a,content:"简短解析"</script></body></html>
      """
    let yd = try YoudaoEntry(html: concise, word: "test")
    precondition(yd.meanings.map(\.translation) == ["测试"] && yd.tags == ["高中"])
    precondition(yd.phones.first?.ipa == "/test/" && yd.summary != nil)
    let choices = DictionaryPreferences.shared
    let oldOrder = choices.order
    let oldBook = choices.bookID
    defer {
      for id in oldOrder.reversed() { choices.move(id, to: 0) }
      choices.use(oldBook)
    }
    precondition(DictionaryOrder.normalized([1, 1, 99, 3]) == [1, 3, 0, 2])
    let s = Store()
    precondition(s.input.isEmpty && s.word.isEmpty && s.definition.isEmpty)
    precondition(
      Store.valid("  hello \n") == "hello" && Store.valid("123") == nil
        && Store.valid(String(repeating: "a", count: 4001)) == nil)
    for id in [1, 2, 3, 0] {
      choices.move(id, to: 0)
      s.lookup("average")
      precondition(s.tab == id && OpenSources().expanded == [id])
      precondition(DictionaryPreferences(defaults: .standard).order == choices.order)
    }
    for id in [LocalBook.bilingual, LocalBook.american]
    where choices.books.contains(where: { $0.id == id }) {
      choices.use(id)
      s.refreshLocal()
      print("Local book:", id, s.definition.prefix(55))
      precondition(
        !s.definition.isEmpty && s.definition.contains("平均") == (id == LocalBook.bilingual))
    }
    for id in [3, 2, 1, 0] { choices.move(id, to: 0) }
    choices.use("")
    s.lookup("This is a test sentence.")
    s.lookup("serendipity")
    try await Task.sleep(for: .milliseconds(250))
    precondition(!s.definition.isEmpty && s.translation.isEmpty)
    print(s.ipa, s.definition.prefix(80))
    let view = NSHostingView(rootView: Home(s: s))
    let w = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 660, height: 490), styleMask: [.borderless],
      backing: .buffered, defer: false)
    view.sizingOptions = []
    w.contentView = view
    for page in ["lookup", "settings"] {
      s.settings = page == "settings"
      try await Task.sleep(for: .milliseconds(150))
      view.layoutSubtreeIfNeeded()
      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
      view.cacheDisplay(in: view.bounds, to: bitmap)
      try bitmap.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: ".build/\(page).png"))
    }
    func findDrag(_ root: NSView) -> DictionaryDragSurface? {
      if let drag = root as? DictionaryDragSurface { return drag }
      for child in root.subviews { if let hit = findDrag(child) { return hit } }
      return nil
    }
    guard let drag = findDrag(view) else { fatalError("Missing drag layer") }
    func moveRow(_ from: Int, _ to: Int) {
      func mouse(_ type: NSEvent.EventType, _ index: Int) -> NSEvent {
        let point = drag.convert(
          CGPoint(x: 60, y: (CGFloat(index) + 0.5) * DictionaryDragSurface.rowHeight), to: nil)
        return NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: 0,
          windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      }
      drag.mouseDown(with: mouse(.leftMouseDown, from))
      drag.mouseDragged(with: mouse(.leftMouseDragged, to))
      drag.mouseUp(with: mouse(.leftMouseUp, to))
    }
    moveRow(1, 0)
    precondition(
      choices.order == [1, 0, 2, 3] && DictionaryPreferences(defaults: .standard).first == 1)
    moveRow(0, 3)
    precondition(choices.order == [0, 2, 3, 1])
    moveRow(3, 1)
    precondition(choices.order == [0, 1, 2, 3])
    print("Drag reorder OK")
    s.lookup("run")
    precondition(!s.definition.hasPrefix("瞤"))
    s.lookup("请翻译这句话。")
    precondition(s.chinese)
    print("Smoke OK")
  }
}

import Carbon
import NaturalLanguage
import SwiftUI

enum PressLookup {
  static func duration(_ seconds: Double) -> Double { min(2, max(0.3, seconds)) }
  static func stationary(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 5 }
  static func token(_ text: String, at index: Int) -> String? {
    let string = text as NSString
    guard index >= 0, index < string.length else { return nil }
    let regex = try? NSRegularExpression(pattern: #"[\p{Latin}\p{M}]+(?:['’\-][\p{Latin}\p{M}]+)*"#)
    if let match = regex?.matches(in: text, range: NSRange(location: 0, length: string.length))
      .first(where: { NSLocationInRange(index, $0.range) })
    {
      return string.substring(with: match.range)
    }
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = text
    let range = tokenizer.tokenRange(at: String.Index(utf16Offset: index, in: text))
    guard NSLocationInRange(index, NSRange(range, in: text)) else { return nil }
    return Store.valid(String(text[range]))
  }
  enum Hit { case found(String), uncertain(String), blocked, missing }
  static func candidates(_ text: String, at index: Int) -> [(String, NSRange)] {
    guard index >= 0, index <= text.utf16.count else { return [] }
    var result = [(String, NSRange)]()
    for offset in [index, index - 1, index + 1] {
      guard let word = token(text, at: offset), word.count <= 80 else { continue }
      let length = word.utf16.count
      let start = max(0, offset - length + 1)
      let end = min(text.utf16.count, offset + length)
      let match = (text as NSString).range(
        of: word, options: .literal, range: NSRange(location: start, length: end - start))
      if match.location != NSNotFound, NSLocationInRange(offset, match),
        !result.contains(where: { $0.1 == match })
      {
        result.append((word, match))
      }
    }
    return result
  }
  static func contains(_ point: CGPoint, box: CGRect, word: String) -> Bool {
    guard box.height > 0, box.width > 0, box.width <= CGFloat(word.count + 1) * box.height,
      box.height < 180
    else { return false }
    return box.insetBy(dx: -0.5, dy: -1.5).contains(point)
  }
  static func word(pid: pid_t, point: CGPoint, chromium: Bool) -> Hit {
    guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return .blocked }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.18)
    if chromium {
      AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
    var hit: AXUIElement?
    AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
    if chromium && hit == nil {
      Thread.sleep(forTimeInterval: 0.08)
      AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
    }
    var cursor = point
    guard let parameter = AXValueCreate(.cgPoint, &cursor) else { return .missing }
    var uncertain: String?
    for _ in 0..<8 {
      guard let node = hit else { break }
      func attr(_ name: String, _ param: CFTypeRef? = nil) -> CFTypeRef? {
        var value: CFTypeRef?
        if let param {
          AXUIElementCopyParameterizedAttributeValue(node, name as CFString, param, &value)
        } else {
          AXUIElementCopyAttributeValue(node, name as CFString, &value)
        }
        return value
      }
      if attr(kAXSubroleAttribute) as? String == "AXSecureTextField" { return .blocked }
      func bounds(_ ns: NSRange) -> CGRect? {
        var span = CFRangeMake(ns.location, ns.length)
        guard let param = AXValueCreate(.cfRange, &span),
          let raw = attr(kAXBoundsForRangeParameterizedAttribute, param),
          CFGetTypeID(raw) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(raw as! AXValue, .cgRect, &rect), !rect.isEmpty else { return nil }
        return rect
      }
      if let raw = attr(kAXRangeForPositionParameterizedAttribute, parameter),
        CFGetTypeID(raw) == AXValueGetTypeID()
      {
        var r = CFRange()
        if AXValueGetValue(raw as! AXValue, .cfRange, &r), r.location >= 0, r.location < 100_000_000
        {
          let start = max(0, r.location - 96)
          let count =
            (attr(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue ?? r.location + 96
          var span = CFRangeMake(start, max(0, min(count, r.location + 96) - start))
          var context: String?
          if let param = AXValueCreate(.cfRange, &span) {
            context = attr(kAXStringForRangeParameterizedAttribute, param) as? String
          }
          if context?.isEmpty != false, let value = attr(kAXValueAttribute) as? String,
            r.location <= value.utf16.count
          {
            context = (value as NSString).substring(
              with: NSRange(location: start, length: min(value.utf16.count - start, 192)))
          }
          if let context {
            for (word, range) in candidates(context, at: r.location - start) {
              if let rect = bounds(NSRange(location: range.location + start, length: range.length))
              {
                if contains(point, box: rect, word: word) { return .found(word) }
              } else if uncertain == nil && NSLocationInRange(r.location - start, range) {
                uncertain = word
              }
            }
          }
        }
      }
      // WebKit may expose text markers rather than integer ranges.
      for direction in ["Right", "Left"] {
        if let marker = attr("AXTextMarkerForPosition", parameter),
          let range = attr("AX\(direction)WordTextMarkerRangeForTextMarker", marker),
          let text = attr("AXStringForTextMarkerRange", range) as? String,
          let word = Store.valid(text), word.count <= 80, token(word, at: 0) == word,
          let rect = attr("AXBoundsForTextMarkerRange", range),
          CFGetTypeID(rect) == AXValueGetTypeID()
        {
          var bounds = CGRect.zero
          if AXValueGetValue(rect as! AXValue, .cgRect, &bounds),
            contains(point, box: bounds, word: word)
          {
            return .found(word)
          }
        }
      }
      // Chromium often supplies a whole static text run, not a character index.
      if attr(kAXRoleAttribute) as? String == kAXStaticTextRole,
        let value = (attr(kAXValueAttribute) as? String) ?? (attr(kAXTitleAttribute) as? String),
        value.utf16.count <= 3000, let text = Store.valid(value)
      {
        if token(text, at: 0) == text && uncertain == nil { uncertain = text }
        let runs = value.ranges(of: #/[\p{Latin}\p{M}]+(?:['’\-][\p{Latin}\p{M}]+)*/#)
        // Use a binary search on the baseline to avoid scanning the first 60 words only.
        var lo = 0
        var hi = runs.count
        while lo < hi {
          let mid = (lo + hi) / 2
          let run = runs[mid]
          guard let box = bounds(NSRange(run, in: value)) else { break }
          if contains(point, box: box, word: String(value[run])) {
            return .found(String(value[run]))
          }
          if point.y < box.minY || (point.y <= box.maxY && point.x < box.minX) {
            hi = mid
          } else {
            lo = mid + 1
          }
        }
      }
      guard let parent = attr(kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID()
      else { break }
      hit = (parent as! AXUIElement)
    }
    return uncertain.map(Hit.uncertain) ?? .missing
  }
  static func placement(_ p: CGPoint, _ screen: CGRect) -> (CGRect, Bool, CGFloat) {
    let above = p.y - screen.minY >= screen.maxY - p.y
    let width = min(420, screen.width - 16)
    let height = min(462, (above ? p.y - screen.minY : screen.maxY - p.y) - 20)
    let x = max(screen.minX + 8, min(p.x - width / 2, screen.maxX - width - 8))
    return (
      CGRect(x: x, y: above ? p.y - height - 12 : p.y + 12, width: width, height: height), above,
      min(width - 26, max(26, p.x - x))
    )
  }
}

private struct CalloutShape: Shape {
  let above: Bool
  let tip: CGFloat
  func path(in rect: CGRect) -> Path {
    let body = CGRect(x: 0, y: above ? 0 : 10, width: rect.width, height: rect.height - 10)
    var path = Path(roundedRect: body, cornerRadius: 18)
    let y = above ? body.maxY : body.minY
    path.move(to: CGPoint(x: tip - 12, y: y))
    path.addLine(to: CGPoint(x: tip, y: above ? rect.maxY : 0))
    path.addLine(to: CGPoint(x: tip + 12, y: y))
    path.closeSubpath()
    return path
  }
}
@MainActor final class OpenSources: ObservableObject {
  @Published var expanded: Set<Int> = [DictionaryPreferences.shared.first]
  @Published var full = false
}
struct PressReader: View {
  @ObservedObject var s: Store
  let above: Bool
  let tip: CGFloat
  let message: String
  let open: () -> Void
  let close: () -> Void
  @StateObject private var sections = OpenSources()
  @ObservedObject var choices = DictionaryPreferences.shared
  let names = ["本机词典", "牛津高阶", "有道词典", "LLM 翻译"]
  let icons = ["book.closed", "character.book.closed", "text.book.closed", "sparkles"]
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Text(s.word.isEmpty ? "长按查词" : s.word).font(.system(size: 21, weight: .semibold)).lineLimit(
          1
        ).textSelection(.enabled)
        Spacer()
        if !s.word.isEmpty {
          Button {
            s.speak(s.chinese ? "zh-CN" : s.accent)
          } label: {
            Image(systemName: "speaker.wave.2")
          }.help("朗读")
        }
        Button(action: open) {
          Image(systemName: s.word.isEmpty ? "gearshape" : "arrow.up.left.and.arrow.down.right")
        }.help(s.word.isEmpty ? "设置" : "在主窗口打开")
        Button(action: close) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
          .help("关闭")
      }.buttonStyle(.plain).font(.system(size: 15)).padding(.horizontal, 18).frame(height: 50)
      Divider()
      if !message.isEmpty {
        Text(message).foregroundStyle(.secondary).frame(
          maxWidth: .infinity, maxHeight: .infinity, alignment: .leading
        ).padding(.horizontal, 18)
      } else {
        ScrollView {
          VStack(spacing: 0) {
            ForEach(choices.order, id: \.self) { i in
              let expanded = sections.expanded.contains(i)
              Button {
                if expanded { sections.expanded.remove(i) } else { sections.expanded.insert(i) }
              } label: {
                HStack(spacing: 9) {
                  Image(systemName: icons[i]).foregroundStyle(Color.accentColor).frame(width: 18)
                  Text(names[i]).font(.headline)
                  Spacer()
                  Image(systemName: expanded ? "chevron.down" : "chevron.right").font(
                    .caption.bold()
                  ).foregroundStyle(.secondary)
                }.padding(.horizontal, 17).frame(height: 40).contentShape(Rectangle())
              }.buttonStyle(.plain)
              if expanded {
                section(i).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12)
              }
              if i != choices.order.last { Divider().padding(.horizontal, 16) }
            }
          }
        }
      }
    }.padding(above ? .bottom : .top, 10).background(
      .regularMaterial, in: CalloutShape(above: above, tip: tip)
    ).translationHost(s)
  }
  @ViewBuilder func section(_ i: Int) -> some View {
    switch i {
    case 0:
      VStack(alignment: .leading, spacing: 7) {
        if let book = choices.book { Text(book.label).font(.caption).foregroundStyle(.secondary) }
        if !s.ipa.isEmpty { Text(s.ipa).foregroundStyle(.secondary).font(.callout) }
        let text = [s.localNote, s.definition, s.translation].filter { !$0.isEmpty }.joined(
          separator: "\n")
        let long = text.count > 100 || text.components(separatedBy: "\n").count > 5
        Text(text).font(.system(size: 15)).lineSpacing(4).lineLimit(
          long && !sections.full ? 5 : nil
        ).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        if long {
          Button(sections.full ? "收起释义" : "展开全部") { sections.full.toggle() }.buttonStyle(.link)
        }
        if s.needsPack { Button("在主窗口下载语言包", action: open) }
      }.padding(.horizontal, 20)
    case 1: OxfordReader(url: s.webURL(1), store: s, inline: true)
    case 2: YoudaoReader(store: s, inline: true)
    default:
      VStack(alignment: .leading, spacing: 10) {
        if !s.answer.isEmpty { Text(s.answer).textSelection(.enabled).lineSpacing(4) }
        Button(s.answer.isEmpty ? "发送给已配置的模型翻译" : "重新翻译") { s.ask() }.disabled(
          s.answer == "正在请求模型…")
      }.padding(.horizontal, 20)
    }
  }
}

struct ReaderScroll<Content: View>: View {
  let inline: Bool
  @ViewBuilder let content: () -> Content
  var body: some View {
    if inline {
      content().fixedSize(horizontal: false, vertical: true)
    } else {
      ScrollView { content() }
    }
  }
}

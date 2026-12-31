import SwiftUI

struct YoudaoEntry {
  struct Meaning {
    let pos: String
    let translation: String
  }
  struct Phone {
    let accent: String
    let ipa: String
  }
  let title: String
  let phones: [Phone]
  let meanings: [Meaning]
  let tags: [String]
  let summary: AttributedString?
  static let session = URLSession(configuration: .ephemeral)

  static func fetch(_ url: URL, word: String) async throws -> Self {
    var request = URLRequest(url: url, timeoutInterval: 12)
    request.setValue("text/html", forHTTPHeaderField: "Accept")
    request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
    let (data, response) = try await session.data(for: request)
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      http.url?.host == "dict.youdao.com", data.count < 5_000_000
    else { throw Problem("有道暂时无法返回词条。") }
    return try Self(html: String(decoding: data, as: UTF8.self), word: word)
  }

  init(html: String, word: String) throws {
    let missing = Problem("有道未提供这条查询的简明释义。")
    guard let start = html.range(of: "<body"),
      let end = html.range(of: "<script", range: start.upperBound..<html.endIndex)?.lowerBound
        ?? html.range(of: "</body>")?.lowerBound, start.lowerBound < end
    else { throw missing }
    let fragment =
      "<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=UTF-8\"></head>"
      + html[start.lowerBound..<end] + "</html>"
    let doc = try XMLDocument(
      data: Data(fragment.utf8), options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    func clean(_ node: XMLNode) -> String {
      (node.stringValue ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
    func first(_ node: XMLNode, _ path: String) throws -> String {
      try node.nodes(forXPath: path).first.map(clean) ?? ""
    }
    let path =
      "//*[@class='dict-book']//*[contains(concat(' ',normalize-space(@class),' '),' simple ')]"
    guard let simple = try doc.nodes(forXPath: path).first else { throw missing }
    let heading = try first(
      doc, "//*[@class='word-head']/*[@class='title']/text()[normalize-space()]")
    title = heading.isEmpty ? word : heading
    phones = try doc.nodes(forXPath: "//*[@class='word-head']//*[@class='per-phone']").compactMap {
      node in
      let accent = try first(node, "./span[1]")
      let ipa = try first(node, ".//*[@class='phonetic']")
      guard ["英", "美"].contains(accent), !ipa.isEmpty else { return nil }
      return Phone(accent: accent, ipa: ipa)
    }
    meanings = try simple.nodes(forXPath: ".//ul[@class='basic']/li").compactMap { row in
      let trans = try first(row, ".//*[@class='trans']")
      if !trans.isEmpty {
        return Meaning(pos: try first(row, ".//*[@class='pos']"), translation: trans)
      }
      let en = try first(row, ".//*[@class='trans-ce']")
      guard !en.isEmpty else { return nil }
      let detail = try first(row, ".//*[contains(@class,'word-exp_tran')]")
      return Meaning(pos: en, translation: detail)
    }
    guard !meanings.isEmpty else { throw missing }
    tags = try simple.nodes(forXPath: ".//*[@class='exam_type-value']").map(clean)
    summary = Self.intro(html)
  }

  // Only decode the introductory paragraph as text, without evaluating the page script.
  private static func intro(_ html: String) -> AttributedString? {
    guard
      let marker = html.range(of: #"type:"A",word:[\w$]+,content:"#, options: .regularExpression),
      let literal = html.range(
        of: #""(?:[^"\\]|\\.)*""#, options: [.regularExpression, .anchored],
        range: marker.upperBound..<html.endIndex),
      let decoded = try? JSONDecoder().decode(String.self, from: Data(html[literal].utf8)),
      let line = decoded.split(separator: "\n").first, line.count <= 450
    else { return nil }
    var result = AttributedString()
    for segment in line.components(separatedBy: "<span class=\"highlight-important\">").enumerated()
    {
      let parts = segment.element.components(separatedBy: "</span>")
      for (idx, value) in parts.enumerated() {
        var text = AttributedString(
          value.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression))
        if segment.offset > 0 && idx == 0 {
          text.backgroundColor = Color.blue.opacity(0.15)
          text.font = .system(size: 14, weight: .semibold)
        }
        result += text
      }
    }
    return result
  }
}

@MainActor final class YoudaoLoader: ObservableObject {
  @Published var entry: YoudaoEntry?
  @Published var failure = ""
  @Published var attempt = 0
  func load(_ url: URL, word: String) async {
    failure = ""
    do {
      let value = try await YoudaoEntry.fetch(url, word: word)
      if !Task.isCancelled { entry = value }
    } catch {
      if !Task.isCancelled {
        failure = (error as? Problem)?.errorDescription ?? "暂时无法读取有道释义，请检查网络。"
      }
    }
  }
}
struct YoudaoReader: View {
  @ObservedObject var store: Store
  var inline = false
  @StateObject private var loader = YoudaoLoader()
  var body: some View {
    Group {
      if let entry = loader.entry {
        ReaderScroll(inline: inline) {
          VStack(alignment: .leading, spacing: 18) {
            Text(entry.title).font(.system(size: 35, weight: .bold, design: .serif))
            if !entry.phones.isEmpty {
              ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { phones(entry) }.fixedSize()
                VStack(alignment: .leading) { phones(entry) }
              }
            }
            if let summary = entry.summary {
              Text(summary).font(.system(size: 14)).lineSpacing(6).foregroundStyle(
                .primary.opacity(0.82)
              ).fixedSize(horizontal: false, vertical: true)
            }
            Text("简明").font(.system(size: 16, weight: .bold)).padding(.bottom, 6).overlay(
              alignment: .bottom
            ) { Capsule().fill(.red).frame(width: 14, height: 3) }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
              ForEach(entry.meanings.indices, id: \.self) { i in
                let row = entry.meanings[i]
                GridRow(alignment: .firstTextBaseline) {
                  Text(row.pos).font(.system(size: 15, weight: .medium, design: .serif).italic())
                    .foregroundStyle(.secondary).frame(
                      maxWidth: row.pos.count > 6 ? 120 : nil, alignment: .leading)
                  Text(row.translation).font(.system(size: 16, weight: .semibold)).lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true).frame(
                      maxWidth: .infinity, alignment: .leading)
                }
              }
            }
            if !entry.tags.isEmpty {
              Text(entry.tags.joined(separator: "    /    ")).font(
                .system(size: 13, weight: .medium)
              ).foregroundStyle(.secondary)
            }
          }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(
            .horizontal, 28
          ).padding(.vertical, 12)
        }
      } else if !loader.failure.isEmpty {
        VStack(spacing: 12) {
          Text(loader.failure).foregroundStyle(.secondary)
          Button("重试") { loader.attempt += 1 }
        }
      } else {
        ProgressView("正在查询有道简明释义…")
      }
    }.task(id: loader.attempt) { await loader.load(store.webURL(2), word: store.word) }
  }
  func phones(_ entry: YoudaoEntry) -> some View {
    ForEach(entry.phones.indices, id: \.self) { i in
      let phone = entry.phones[i]
      Button {
        store.speak(phone.accent == "英" ? "en-GB" : "en-US")
      } label: {
        HStack(spacing: 7) {
          Text(phone.accent).fontWeight(.semibold)
          Text(phone.ipa).foregroundStyle(.secondary)
          Image(systemName: "speaker.wave.2.fill").foregroundStyle(.red).font(.caption)
        }.font(.system(size: 14)).padding(.horizontal, 12).padding(.vertical, 8).background(
          .quaternary.opacity(0.55), in: Capsule())
      }.buttonStyle(.plain).disabled(store.busy).help("系统朗读 · \(phone.accent)音")
    }
  }
}

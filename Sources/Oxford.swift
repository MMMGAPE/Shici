import AVFoundation
import SwiftUI

struct OxfordEntry {
  struct Sense {
    let definition: String
    let examples: [AttributedString]
    let mainCount: Int
    let level: String
    let grammar: String
  }
  struct Pronunciation {
    let ipa: String
    let audio: URL?
    let british: Bool
  }
  let pronunciations: [Pronunciation]
  let level: String
  let grammar: String
  let title: String
  let part: String
  let senses: [Sense]
  let origin: String

  static let session = URLSession(configuration: .ephemeral)
  private final class Cached: NSObject {
    let entry: OxfordEntry
    let created = Date()
    init(_ entry: OxfordEntry) { self.entry = entry }
  }
  private static let cache: NSCache<NSURL, Cached> = {
    let cache = NSCache<NSURL, Cached>()
    cache.countLimit = 32
    return cache
  }()
  static func fetch(_ url: URL) async throws -> OxfordEntry {
    if let cached = cache.object(forKey: url as NSURL),
      Date().timeIntervalSince(cached.created) < 600
    {
      return cached.entry
    }
    var result: OxfordEntry?
    // Simple headwords usually resolve without the search endpoint's two redirects.
    if let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
      $0.name == "q"
    })?.value,
      q.range(of: "^[A-Za-z]{1,60}$", options: .regularExpression) != nil,
      let direct = URL(
        string: "https://www.oxfordlearnersdictionaries.com/definition/english/" + q.lowercased()
          + "?q=" + q)
    {
      do { result = try await requestEntry(direct) } catch is Problem
      { /* inflection or missing slug */  }
    }
    try Task.checkCancellation()
    if result == nil { result = try await requestEntry(url) }
    guard let result else { throw Problem("没有找到词条。") }
    cache.setObject(Cached(result), forKey: url as NSURL)
    return result
  }
  private static func requestEntry(_ url: URL) async throws -> OxfordEntry {
    var request = URLRequest(url: url, timeoutInterval: 16)
    request.setValue("text/html", forHTTPHeaderField: "Accept")
    let (data, response) = try await session.data(for: request)
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      http.url?.host == "www.oxfordlearnersdictionaries.com", data.count < 5_000_000
    else { throw Problem("牛津官网暂时无法返回词条。") }
    return try OxfordEntry(html: data)
  }

  init(html: Data) throws {
    // Parse the HTML response only. No web view, scripts, frames or subresource requests.
    let doc = try XMLDocument(
      data: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    let missing = Problem("没有找到可显示的牛津词条，请检查拼写或换用单词原形。")
    guard let entry = try doc.nodes(forXPath: "//*[@class='entry']").first else { throw missing }
    func text(_ node: XMLNode) -> String {
      (node.stringValue ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
    func first(_ node: XMLNode, _ path: String) throws -> String {
      try node.nodes(forXPath: path).first.map(text) ?? ""
    }
    func levelOf(_ node: XMLNode) throws -> String {
      let symbol = try first(
        node, ".//*[starts-with(@class,'ox3ksym_') or starts-with(@class,'ox5ksym_')]/@class")
      return symbol.split(separator: "_").last?.uppercased() ?? ""
    }
    func example(_ node: XMLNode, emphasis: Bool = false, bold: Bool = false) -> AttributedString {
      let cls = (node as? XMLElement)?.attribute(forName: "class")?.stringValue ?? ""
      let italic = emphasis || ["x", "unx"].contains(cls)
      let strong = bold || ["cf", "cl"].contains(cls)
      if node.kind == .text {
        var part = AttributedString(node.stringValue ?? "")
        var font = Font.system(size: 16, weight: strong ? .bold : .regular)
        if italic { font = font.italic() }
        part.font = font
        return part
      }
      var output = AttributedString()
      for child in node.children ?? [] { output += example(child, emphasis: italic, bold: strong) }
      return output
    }
    let header = try entry.nodes(forXPath: ".//*[@class='webtop']").first
    level = try header.map(levelOf) ?? ""
    grammar = try header.map { try first($0, "./*[@class='grammar']") } ?? ""
    pronunciations = try [true, false].compactMap { british in
      let cls = british ? "phons_br" : "phons_n_am"
      guard let row = try header?.nodes(forXPath: ".//*[@class='\(cls)']").first else { return nil }
      let ipa = try first(row, ".//*[@class='phon']")
      let src = try first(row, ".//*/@data-src-mp3")
      let audio = URL(string: src).flatMap { u in
        u.scheme == "https" && u.host == "www.oxfordlearnersdictionaries.com"
          && u.path.hasPrefix("/media/english/") ? u : nil
      }
      return Pronunciation(ipa: ipa, audio: audio, british: british)
    }
    title = try first(entry, ".//*[@class='headword']")
    part = try first(entry, ".//*[@class='pos']")
    origin = try first(entry, ".//*[@unbox='wordorigin']//*[@class='body']")
    let nodes = try entry.nodes(
      forXPath:
        ".//*[@class='sense' and not(ancestor::*[@class='idioms' or @class='idm-g' or @class='unbox'])]"
    )
    senses = try nodes.compactMap { node in
      let definition = try first(node, ".//*[@class='def' and not(ancestor::*[@class='unbox'])]")
      guard !definition.isEmpty else { return nil }
      let main = try node.nodes(
        forXPath:
          ".//*[@class='examples' and not(ancestor::*[@class='unbox' or @class='collapse'])]/li")
      let extra = try node.nodes(
        forXPath:
          ".//*[@unbox='extra_examples' or (@class='collapse' and .//*[@unbox='extra_examples'])]//*[@class='examples']/li"
      )
      return Sense(
        definition: definition, examples: (main + extra).map { example($0) }, mainCount: main.count,
        level: try levelOf(node), grammar: try first(node, "./*[@class='grammar']"))
    }
    guard !title.isEmpty, !senses.isEmpty else { throw missing }
  }
}

@MainActor final class OxfordLoader: ObservableObject {
  @Published var entry: OxfordEntry?
  @Published var failure = ""
  @Published var attempt = 0
  var playback: Task<Void, Never>?
  func play(_ pronunciation: OxfordEntry.Pronunciation, store: Store) {
    playback?.cancel()
    store.player?.stop()
    store.synth.stopSpeaking(at: .immediate)
    let id = store.version
    playback = Task {
      do {
        guard let url = pronunciation.audio else { throw Problem("缺少音频") }
        let (data, _) = try await OxfordEntry.session.data(
          for: URLRequest(url: url, timeoutInterval: 5))
        guard !Task.isCancelled, store.version == id, !store.busy else { return }
        store.player = try AVAudioPlayer(data: data)
        if store.player?.play() != true { throw Problem("音频不可用") }
      } catch {
        if !Task.isCancelled && store.version == id && !store.busy {
          store.speak(pronunciation.british ? "en-GB" : "en-US")
        }
      }
    }
  }
  func load(_ url: URL) async {
    failure = ""
    do {
      let result = try await OxfordEntry.fetch(url)
      if !Task.isCancelled { entry = result }
    } catch {
      if !Task.isCancelled {
        failure = (error as? Problem)?.errorDescription ?? "暂时无法读取词条，请检查网络后重试。"
      }
    }
  }
}

struct OxfordReader: View {
  let url: URL
  @ObservedObject var store: Store
  var inline = false
  @StateObject private var loader = OxfordLoader()
  @Environment(\.colorScheme) private var scheme
  private var navy: Color {
    scheme == .dark
      ? Color(red: 0.57, green: 0.74, blue: 1) : Color(red: 0.10, green: 0.20, blue: 0.39)
  }
  var body: some View {
    Group {
      if let entry = loader.entry {
        ReaderScroll(inline: inline) {
          LazyVStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
              HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(entry.title).font(.system(size: 33, weight: .bold)).foregroundStyle(navy)
                Text(entry.part).font(.system(size: 20).italic())
              }
              badge(entry.level)
              ForEach(entry.pronunciations.indices, id: \.self) { i in
                let row = entry.pronunciations[i]
                HStack(spacing: 6) {
                  Button {
                    loader.play(row, store: store)
                  } label: {
                    Image(systemName: "speaker.wave.3.fill").font(.system(size: 17))
                      .foregroundStyle(
                        row.british
                          ? (scheme == .dark ? navy : Color(red: 0.15, green: 0.2, blue: 0.55))
                          : (scheme == .dark ? Color.pink : Color(red: 0.8, green: 0.05, blue: 0.26)))
                  }.buttonStyle(.plain).disabled(store.busy).help(row.british ? "英音" : "美音")
                  Text(row.ipa).font(.system(size: 17))
                }
              }
              if !entry.grammar.isEmpty { Text(entry.grammar).foregroundStyle(.secondary) }
            }
            ForEach(entry.senses.indices, id: \.self) { i in
              let sense = entry.senses[i]
              HStack(alignment: .top, spacing: 12) {
                Text(String(i + 1)).fontWeight(.semibold).frame(minWidth: 16, alignment: .leading)
                  .padding(.top, 2)
                VStack(alignment: .leading, spacing: 11) {
                  HStack(alignment: .top, spacing: 6) {
                    badge(sense.level)
                    Text(
                      [sense.grammar, sense.definition].filter { !$0.isEmpty }.joined(
                        separator: " ")
                    ).lineSpacing(3)
                  }
                  examples(sense.examples.prefix(sense.mainCount))
                  if sense.examples.count > sense.mainCount {
                    DisclosureGroup("Extra Examples") {
                      VStack(alignment: .leading, spacing: 11) {
                        examples(sense.examples.dropFirst(sense.mainCount))
                      }.padding(.top, 10)
                    }.foregroundStyle(navy).tint(navy)
                  }
                }
              }
            }
            if !entry.origin.isEmpty {
              Divider()
              Text("Word Origin").font(.headline).foregroundStyle(navy)
              Text(entry.origin).lineSpacing(4)
            }
          }.font(.system(size: 16)).foregroundStyle(Color.primary.opacity(0.88)).textSelection(
            .enabled
          )
          .padding(14)
        }
      } else if !loader.failure.isEmpty {
        VStack(spacing: 12) {
          Text(loader.failure).foregroundStyle(.secondary)
          Button("重试") { loader.attempt += 1 }
        }
      } else {
        ProgressView("正在查询牛津高阶…")
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity).task(id: loader.attempt) {
      await loader.load(url)
    }.onDisappear { loader.playback?.cancel() }
  }
  @ViewBuilder func badge(_ level: String) -> some View {
    if !level.isEmpty {
      HStack(spacing: 2) {
        Image(systemName: "key.fill").font(.system(size: 12)).rotationEffect(.degrees(135))
          .foregroundStyle(.white).frame(width: 21, height: 21).background(navy, in: Circle())
        Text(level).font(.system(size: 13, weight: .semibold)).foregroundStyle(navy).padding(
          .trailing, 5)
      }.overlay(Capsule().stroke(navy, lineWidth: 1)).fixedSize()
    }
  }
  func examples(_ lines: ArraySlice<AttributedString>) -> some View {
    ForEach(lines.indices, id: \.self) { i in
      HStack(alignment: .firstTextBaseline, spacing: 9) {
        Text("•").foregroundStyle(.secondary)
        Text(lines[i]).lineSpacing(4).foregroundStyle(Color.primary.opacity(0.88)).fixedSize(
          horizontal: false, vertical: true)
      }
    }
  }
}

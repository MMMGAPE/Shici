import SwiftUI
import Translation

let jade = Color(nsColor: .systemGreen)

@available(macOS 26.0, *)
private struct WindowMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSGlassEffectView {
    let view = NSGlassEffectView()
    view.style = .regular
    view.cornerRadius = 16
    return view
  }
  func updateNSView(_ view: NSGlassEffectView, context: Context) {
    view.tintColor =
      context.environment.colorScheme == .dark
      ? NSColor.black.withAlphaComponent(0.45) : NSColor.white.withAlphaComponent(0.65)
  }
}

struct Home: View {
  @ObservedObject var s: Store
  @ObservedObject var updates = Updates.shared
  @FocusState var focused: Bool
  @AppStorage("azure") var azure = false
  @AppStorage("selection") var selection = false
  @AppStorage("longPress") var longPress = true
  @Environment(\.colorScheme) var scheme
  @Environment(\.accessibilityReduceTransparency) var opaque
  @ObservedObject var choices = DictionaryPreferences.shared
  var body: some View {
    VStack(spacing: 0) {
      if s.settings {
        Text("拾词设置").font(.headline).frame(height: 44)
        Options(s: s).padding(.bottom, 14).padding(.horizontal, 16)
      } else {
        ZStack {
          Picker("词典", selection: $s.tab) {
            ForEach(choices.order, id: \.self) { i in Text(DictionaryOrder.titles[i]).tag(i) }
          }.labelsHidden().pickerStyle(.segmented).frame(width: 300).disabled(s.word.isEmpty)
          HStack(spacing: 4) {
            Spacer()
            if updates.available != nil {
              tool("arrow.down.circle.fill", "有新版本，查看更新", color: .accentColor) { s.settings = true }
                .disabled(s.busy)
            }
            if (selection || longPress) && !s.selectionTrusted {
              tool("exclamationmark.triangle.fill", "划词需要辅助功能授权", color: .orange) {
                s.settings = true
              }.disabled(s.busy)
            }
          }.padding(.trailing, 14)
        }.frame(height: 48)
        if !s.warning.isEmpty {
          Text(s.warning).foregroundStyle(.orange).font(.callout).padding(.bottom, 6)
        }
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
        if !s.feedback.isEmpty || s.busy {
          HStack(spacing: 8) {
            Image(systemName: s.recording ? "waveform" : "ear").foregroundStyle(
              s.recording ? Color.red : Color.secondary)
            Text(s.feedback).lineLimit(3).font(.callout)
            Spacer()
            if s.hasClip { Button("回听") { s.replay() }.disabled(s.busy) }
          }.padding(.horizontal, 24).padding(.vertical, 6)
        }
        commandBar.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 12)
      }
    }.frame(minWidth: 540, maxWidth: .infinity, minHeight: 350, maxHeight: .infinity)
      .background {
        if opaque {
          Color(nsColor: .windowBackgroundColor)
        } else if #available(macOS 26.0, *) {
          WindowMaterial().overlay {
            if scheme == .light { RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.48)) }
          }.allowsHitTesting(false)
        } else {
          Rectangle().fill(.regularMaterial)
        }
      }
      .onChange(of: s.focus) { _, _ in focused = true }.onAppear { focused = true }
      .onChange(of: s.settings) { _, open in focused = !open }
      .translationHost(s)
  }
  @ViewBuilder var content: some View {
    if s.word.isEmpty {
      VStack(spacing: 12) {
        Image(systemName: "book.open").font(.system(size: 36, weight: .light)).foregroundStyle(
          .tertiary)
        Text("输入单词或句子，按回车查询").foregroundStyle(.secondary)
      }
    } else if s.tab == 1 {
      OxfordReader(url: s.webURL(1), store: s).id(s.webURL(1)).padding(.horizontal, 12)
    } else if s.tab == 2 {
      YoudaoReader(store: s).id(s.word)
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text(s.word).font(.system(size: s.word.count > 28 ? 20 : 34, weight: .semibold))
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 14) {
            if s.chinese {
              voice("中文", "zh-CN")
            } else {
              voice("美音", "en-US")
              voice("英音", "en-GB")
            }
            Text(s.ipa).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(
              horizontal: false, vertical: true)
          }
          Divider()
          if s.tab == 0 {
            LocalBookPicker(store: s).controlSize(.small).frame(maxWidth: 400, alignment: .leading)
            if !s.localNote.isEmpty { Text(s.localNote).foregroundStyle(.secondary) }
            if !s.definition.isEmpty { definitions }
            if !s.translation.isEmpty { result("Apple 翻译", s.translation) }
            if s.needsPack {
              Button(s.downloading ? "正在准备…" : "下载中英语言包") {
                s.downloading = true
                s.translationID = s.version
              }.disabled(s.downloading)
            }
          } else {
            result("模型翻译", s.answer.isEmpty ? "点击翻译后，当前查询内容将发送至你设置的模型接口。" : s.answer)
            Button("使用 LLM 翻译") { s.ask() }.buttonStyle(.borderedProminent)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 30).padding(
          .vertical, 16)
      }.id(s.version)
    }
  }
  var definitions: some View {
    let lines = s.definition.components(separatedBy: "\n")
    return LazyVStack(alignment: .leading, spacing: 11) {
      ForEach(lines.indices, id: \.self) { i in
        let line = lines[i]
        let example = line.hasPrefix("▸")
        let numbered = line.first.map { "①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳".contains($0) } ?? false
        let part =
          i == 0 && lines.count > 1 && line.count < 27 && !numbered
          && line.allSatisfy { $0.isASCII }
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          if example || numbered {
            Text(example ? "•" : String(line.prefix(1))).foregroundStyle(
              example ? Color.secondary : Color.accentColor
            ).font(.system(size: 16, weight: .medium))
          }
          Text(
            (example || numbered ? String(line.dropFirst()) : line).trimmingCharacters(
              in: .whitespaces)
          )
          .font(.system(size: part ? 14 : example ? 15 : 17, weight: part ? .medium : .regular))
          .italic(part)
          .foregroundStyle(part || example ? Color.secondary : Color.primary).lineSpacing(5)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.padding(.leading, example ? 14 : 0)
      }
    }
  }
  var commandBar: some View {
    HStack(spacing: 3) {
      Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(
        focused ? Color.accentColor : Color.secondary
      ).padding(.trailing, 5)
      TextField("输入单词或句子", text: $s.input).textFieldStyle(.plain).font(.system(size: 15)).focused(
        $focused
      ).onSubmit { submit() }.frame(minWidth: 110)
      if !s.input.isEmpty {
        tool("xmark.circle.fill", "清空", color: .secondary) {
          s.input = ""
          focused = true
        }
      }
      tool("return", "查询（回车）") { submit() }
      Divider().frame(height: 18).padding(.horizontal, 5)
      if !s.word.isEmpty && !s.chinese && s.word.count <= 160 {
        tool(
          s.recording ? "stop.circle.fill" : "mic",
          s.recording ? "停止录音" : azure ? "跟读 · 上传至 Azure 评分" : "跟读 · 本机识别",
          color: s.recording ? .red : .primary
        ) { s.record() }.disabled(s.busy && !s.recording)
      }
      tool(
        s.pinned ? "pin.fill" : "pin", s.pinned ? "取消置顶" : "保持显示",
        color: s.pinned ? .accentColor : .primary
      ) { s.pinned.toggle() }
      tool("gearshape", "设置（⌘,）") { s.settings = true }.keyboardShortcut(",", modifiers: .command)
        .disabled(s.busy)
    }.padding(.leading, 17).padding(.trailing, 12).frame(height: 46).commandMaterial()
  }
  func submit() {
    s.lookup(s.input)
    focused = false
  }
  func tool(_ name: String, _ hint: String, color: Color = .primary, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Image(systemName: name).font(.system(size: 15, weight: .medium)).foregroundStyle(color).frame(
        width: 29, height: 29
      ).contentShape(Circle())
    }.buttonStyle(.borderless).help(hint).accessibilityLabel(hint)
  }
  func voice(_ name: String, _ lang: String) -> some View {
    Button {
      s.speak(lang)
    } label: {
      Label(name, systemImage: "speaker.wave.2.fill").font(.system(size: 13, weight: .medium))
        .fixedSize()
    }.buttonStyle(.link).disabled(s.busy)
  }
  func result(_ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.subheadline).foregroundStyle(.secondary)
      Text(text).font(.system(size: 17)).lineSpacing(6).textSelection(.enabled).fixedSize(
        horizontal: false, vertical: true)
    }
  }
}
struct Options: View {
  @ObservedObject var s: Store
  @AppStorage("clipboard") var clipboard = true
  @AppStorage("copyFallback") var copyFallback = true
  @AppStorage("selection") var selection = false
  @AppStorage("longPress") var longPress = true
  @AppStorage("pointOCR") var pointOCR = false
  @AppStorage("holdSeconds") var holdSeconds = 0.6
  @AppStorage("endpoint") var endpoint = ""
  @AppStorage("model") var model = ""
  @AppStorage("accent") var accent = "en-US"
  @AppStorage("azure") var azure = false
  @AppStorage("region") var region = ""
  @StateObject var fields = Fields()
  var body: some View {
    Form {
      DictionarySection(store: s)
      UpdateSection()
      Section("取词") {
        Toggle("⇧⌘D读取最近 15 秒复制的文字", isOn: $clipboard)
        Toggle("划词后显示拾词手势图标", isOn: $selection).onChange(of: selection) { _, on in
          if on {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
          }
        }
        Toggle("长按查词气泡", isOn: $longPress).onChange(of: longPress) { _, enabled in
          if enabled {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
          }
        }
        if longPress {
          HStack {
            Text("按住时长")
            Slider(value: $holdSeconds, in: 0.3...2, step: 0.1)
            Text(String(format: "%.1f 秒", holdSeconds)).monospacedDigit()
          }
          Toggle("长按取词失败时使用本机 OCR", isOn: $pointOCR).onChange(of: pointOCR) { _, enabled in
            if enabled && !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
          }
          if pointOCR {
            Text("仅识别指针附近 380 × 80 点的区域，图片不保存、不上传。").font(.caption).foregroundStyle(.secondary)
            Button("打开系统设置 → 屏幕与系统音频录制") {
              NSWorkspace.shared.open(
                URL(
                  string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
              )
            }
          }
          Text("触控板按下或鼠标左键按住不动。联网查询按上方默认词典设置执行。 ").font(.caption).foregroundStyle(.secondary)
        }
        if selection || longPress {
          Text(
            s.selectionTrusted ? "辅助功能已授权" : "尚未授权：请在辅助功能中开启拾词。若已开启，请移除旧条目并重新添加当前版本。"
          )
          .foregroundStyle(s.selectionTrusted ? jade : Color.orange).fixedSize(
            horizontal: false, vertical: true)
          if selection { Toggle("点击拾词图标取词失败时临时复制选区并恢复剪贴板", isOn: $copyFallback) }
          Button("在访达中定位当前拾词.app") {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
          }
          Button("打开系统设置 → 辅助功能") {
            NSWorkspace.shared.open(
              URL(
                string:
                  "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
          }
        }
        Text("切换到牛津高阶或有道时，会将当前查询交给对应网站。浏览本机结果无需联网查词。").foregroundStyle(.secondary).font(.caption)
      }
      Section("LLM · Chat Completions 兼容接口") {
        TextField("接口地址", text: $endpoint, prompt: Text("https://…/v1"))
        Text("可填基础地址（如 https://…/v1）或完整的 /chat/completions 地址。")
          .font(.caption).foregroundStyle(.secondary)
        TextField("模型名", text: $model)
        SecureField("API Key", text: $fields.key, prompt: Text("留空保持不变"))
        Button("保存模型密钥") {
          save("llm", fields.key)
          fields.key = ""
        }.disabled(fields.key.isEmpty)
      }
      Section("英语跟读") {
        Picker("目标口音", selection: $accent) {
          Text("美式").tag("en-US")
          Text("英式").tag("en-GB")
        }
        Toggle("使用 Azure Speech 云端评分", isOn: $azure)
        if azure {
          Text("每次跟读将上传原文和录音，服务可能收费。").foregroundStyle(.secondary)
          TextField("资源地区", text: $region, prompt: Text("eastus"))
          SecureField("Speech Key", text: $fields.speech)
          Button("保存语音密钥") {
            save("azure", fields.speech)
            fields.speech = ""
          }.disabled(fields.speech.isEmpty)
        }
      }
      Button("清除两个已存密钥", role: .destructive) {
        save("llm", "")
        save("azure", "")
      }
    }.formStyle(.grouped).scrollContentBackground(.hidden)
    HStack {
      Button("退出拾词") { NSApp.terminate(nil) }
      Text(fields.status).lineLimit(1)
      Spacer()
      Button("完成") { s.settings = false }.keyboardShortcut(.defaultAction)
    }
  }
  func save(_ name: String, _ value: String) {
    do {
      _ = try secret(name, value)
      fields.status = value.isEmpty ? "密钥已移除" : "已保存至钥匙串"
    } catch { fields.status = error.localizedDescription }
  }
}
final class Fields: ObservableObject {
  @Published var key = ""
  @Published var speech = ""
  @Published var status = ""
}

extension View {
  @ViewBuilder func commandMaterial() -> some View {
    if #available(macOS 26, *) {
      self.glassEffect(.regular, in: Capsule())
    } else {
      self.background(.thickMaterial, in: Capsule()).overlay(Capsule().stroke(.quaternary))
    }
  }
  @MainActor func translationHost(_ store: Store) -> some View {
    background {
      if #available(macOS 15, *), let id = store.translationID {
        Color.clear.frame(width: 1, height: 1).translationTask(
          .init(source: store.from, target: store.to)
        ) { session in
          guard id == store.version else { return }
          await store.download(session)
        }.id(id)
      }
    }
  }
}

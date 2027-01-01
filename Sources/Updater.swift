import AppKit
import CryptoKit
import SwiftUI

struct MacRelease {
  let version: String
  let url: URL
  let size: Int
  let digest: String
  static let page = URL(string: "https://github.com/MMMGAPE/Shici/releases")!
  private static let api = URL(
    string: "https://api.github.com/repos/MMMGAPE/Shici/releases/latest")!
  static func components(_ value: String) throws -> [Int] {
    guard
      value.range(of: #"^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}$"#, options: .regularExpression) != nil
    else { throw Problem("无法识别版本号。") }
    return value.split(separator: ".").compactMap { Int($0) }
  }
  static func parse(_ data: Data, current: String) throws -> MacRelease? {
    struct Release: Decodable {
      struct Asset: Decodable {
        let name: String
        let digest: String?
        let size: Int
        let browser_download_url: URL
      }
      let tag_name: String
      let draft: Bool
      let prerelease: Bool
      let assets: [Asset]
    }
    let r = try JSONDecoder().decode(Release.self, from: data)
    guard !r.draft, !r.prerelease, r.tag_name.hasPrefix("v") else { throw Problem("未找到正式版。") }
    let version = String(r.tag_name.dropFirst())
    guard try components(current).lexicographicallyPrecedes(components(version)) else { return nil }
    let name = "Shici-\(version)-universal.dmg"
    guard let asset = r.assets.first(where: { $0.name == name }), asset.size > 0,
      asset.size <= 100_000_000,
      asset.browser_download_url.absoluteString
        == "\(page.absoluteString)/download/v\(version)/\(name)",
      let hash = asset.digest,
      hash.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil
    else { throw Problem("未找到可校验的 Mac 通用安装包。") }
    return MacRelease(
      version: version, url: asset.browser_download_url, size: asset.size,
      digest: String(hash.dropFirst(7)))
  }
  static func latest(current: String) async throws -> MacRelease? {
    var request = URLRequest(
      url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    request.setValue("Shici/\(current)", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      http.url?.host == "api.github.com"
    else { throw Problem("未能连接 GitHub 更新服务，请稍后再试。") }
    return try parse(data, current: current)
  }
  func download() async throws -> URL {
    let (file, response) = try await URLSession.shared.download(
      for: URLRequest(url: url, timeoutInterval: 90))
    guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
      throw Problem("安装包下载失败。")
    }
    return file
  }
  func verify(_ file: URL) throws {
    guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else {
      throw Problem("下载文件大小不符。")
    }
    let hash = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map {
      String(format: "%02x", $0)
    }.joined()
    guard hash == digest else { throw Problem("安装包校验失败，已取消更新。") }
  }
}

enum MacInstaller {
  static let fm = FileManager.default
  static func command(_ tool: String, _ args: [String]) throws {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: tool)
    proc.arguments = args
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = FileHandle.nullDevice
    try proc.run()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else { throw Problem("无法验证或载入更新包，原应用未替换。") }
  }
  static func validate(_ app: URL, version: String) throws {
    // Pin the exact signing certificate and identifier, not the mutable release metadata.
    let requirement =
      #"identifier "app.local.shici" and certificate leaf = H"d1dee5ab6f96ae082ac09d76ca9439815bb5ebad""#
    try command(
      "/usr/bin/codesign",
      ["--verify", "--strict", "--all-architectures", "-R=" + requirement, app.path])
    let info =
      try PropertyListSerialization.propertyList(
        from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil)
      as? [String: Any]
    guard info?["CFBundleShortVersionString"] as? String == version,
      info?["CFBundleIdentifier"] as? String == "app.local.shici",
      info?["CFBundleExecutable"] as? String == "Shici",
      let minimum = info?["LSMinimumSystemVersion"] as? String,
      minimum.compare(
        ProcessInfo.processInfo.operatingSystemVersionStringForUpdate, options: .numeric)
        != .orderedDescending
    else { throw Problem("更新包版本或系统要求不符，已取消更新。") }
  }
  static func install(_ release: MacRelease, image: URL, app: URL, current: String) throws {
    guard
      try MacRelease.components(current).lexicographicallyPrecedes(
        MacRelease.components(release.version))
    else { throw Problem("不能安装相同或更低版本。") }
    let parent = app.deletingLastPathComponent()
    guard fm.isWritableFile(atPath: parent.path), !app.path.contains("/AppTranslocation/"),
      !app.path.hasPrefix("/Volumes/拾词"),
      try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
    else { throw Problem("请先将拾词放入可写的应用程序文件夹，再打开更新。") }
    try validate(app, version: current)
    try release.verify(image)
    let work = try fm.url(
      for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
    defer { try? fm.removeItem(at: work) }
    let mount = work.appendingPathComponent("volume")
    let staged = work.appendingPathComponent("new.app")
    try fm.createDirectory(at: mount, withIntermediateDirectories: false)
    try command(
      "/usr/bin/hdiutil",
      ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
    do {
      defer { try? command("/usr/bin/hdiutil", ["detach", mount.path]) }
      let source = mount.appendingPathComponent("拾词.app")
      guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
        throw Problem("安装包结构异常。")
      }
      try fm.copyItem(at: source, to: staged)
    }
    try validate(staged, version: release.version)
    // Recheck the destination after staging, in case another installer has updated it.
    try validate(app, version: current)
    // Both paths are on the same filesystem. Atomic exchange leaves the original intact on failure.
    guard renamex_np(staged.path, app.path, UInt32(RENAME_SWAP)) == 0 else {
      throw Problem("系统未允许替换应用，请检查所在文件夹的写入权限。")
    }
  }
}
extension ProcessInfo {
  fileprivate var operatingSystemVersionStringForUpdate: String {
    let v = operatingSystemVersion
    return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
  }
}

@MainActor final class Updates: ObservableObject {
  static let shared = Updates()
  let current =
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.3"
  @Published var available: MacRelease?
  @Published var message = ""
  @Published var working = false
  func periodic() {
    guard prefs.bool(forKey: "autoCheck"),
      Date().timeIntervalSince1970 - prefs.double(forKey: "lastCheck") >= 86400
    else { return }
    check()
  }
  func check() {
    guard !working else { return }
    working = true
    message = "正在检查更新…"
    Task {
      defer { working = false }
      do {
        available = try await MacRelease.latest(current: current)
        prefs.set(Date().timeIntervalSince1970, forKey: "lastCheck")
        message = available.map { "发现新版本 \($0.version)" } ?? "当前已是最新版本"
      } catch { message = "检查失败：" + error.localizedDescription }
    }
  }
  func update() {
    guard !working, let release = available else { return }
    working = true
    message = "正在下载 \(release.version)…"
    let path = Bundle.main.bundleURL
    let currentVersion = current
    Task {
      defer {
        working = false
      }
      do {
        let file = try await release.download()
        defer { try? FileManager.default.removeItem(at: file) }
        message = "正在校验签名并安装…"
        try await Task.detached {
          try MacInstaller.install(release, image: file, app: path, current: currentVersion)
        }.value
        message = "更新已完成，正在重新打开拾词…"
        available = nil
        let restart = Process()
        restart.executableURL = URL(fileURLWithPath: "/bin/sh")
        restart.arguments = [
          "-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open "$2""#,
          "Shici", String(ProcessInfo.processInfo.processIdentifier), path.path,
        ]
        do {
          try restart.run()
          NSApp.terminate(nil)
        } catch { message = "更新已安装，请手动退出并重新打开拾词。" }
      } catch { message = "更新失败：" + error.localizedDescription }
    }
  }
}
struct UpdateSection: View {
  @ObservedObject var updates = Updates.shared
  @AppStorage("autoCheck") var autoCheck = false
  var body: some View {
    Section("软件更新") {
      HStack {
        Text("拾词 \(updates.current)")
        Spacer()
        if updates.working { ProgressView().controlSize(.small) }
        Button("检查更新") { updates.check() }.disabled(updates.working)
        if updates.available != nil {
          Button("下载并重启") { updates.update() }.buttonStyle(.borderedProminent).disabled(
            updates.working)
        }
      }
      if !updates.message.isEmpty {
        Text(updates.message).foregroundStyle(.secondary).textSelection(.enabled)
      }
      Toggle("每天自动检查更新", isOn: $autoCheck).onChange(of: autoCheck) { _, on in
        if on { updates.periodic() }
      }
      Link("查看 GitHub 发布记录", destination: MacRelease.page)
    }
  }
}

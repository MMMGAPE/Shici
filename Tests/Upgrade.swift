import Foundation

// Run with an expendable 1.0.1 app and the published 1.0.2 universal disk image.
@main struct Upgrade {
  static func main() async throws {
    let fm = FileManager.default
    let args = CommandLine.arguments
    guard args.count >= 2 else { throw Problem("Usage: Upgrade <1.0.1.app> [1.0.2.dmg]") }
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let target = dir.appendingPathComponent("拾词.app")
    try fm.copyItem(at: URL(fileURLWithPath: args[1]), to: target)
    let url = URL(string: "https://api.github.com/repos/MMMGAPE/Shici/releases/tags/v1.0.2")!
    let (data, _) = try await URLSession.shared.data(from: url)
    guard let release = try MacRelease.parse(data, current: "1.0.1") else {
      throw Problem("Missing 1.0.2 fixture")
    }
    let image: URL
    if args.count == 3 {
      image = URL(fileURLWithPath: args[2])
    } else {
      image = try await release.download()
    }
    try release.verify(image)
    let bad = MacRelease(
      version: release.version, url: release.url, size: release.size,
      digest: String(repeating: "0", count: 64))
    do {
      try MacInstaller.install(bad, image: image, app: target, current: "1.0.1")
      fatalError("Bad digest accepted")
    } catch let e as Problem { precondition(e.localizedDescription.contains("校验失败")) }
    try MacInstaller.validate(target, version: "1.0.1")
    try MacInstaller.install(release, image: image, app: target, current: "1.0.1")
    try MacInstaller.validate(target, version: release.version)
    print("Bad digest rejected; updated temporary app; identifier, version and signature verified")
  }
}

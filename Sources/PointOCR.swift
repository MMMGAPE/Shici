import AppKit
import Carbon
import CoreText
import ScreenCaptureKit
import Vision

enum PointOCR {
  static func read(at point: CGPoint, screen: CGRect) async -> String? {
    guard !IsSecureEventInputEnabled(), CGPreflightScreenCaptureAccess() else { return nil }
    let area = CGRect(x: point.x - 190, y: point.y - 40, width: 380, height: 80).integral
      .intersection(screen)
    guard area.contains(point) else { return nil }
    let image: CGImage
    do {
      if #available(macOS 15.2, *) {
        image = try await SCScreenshotManager.captureImage(in: area)
      } else {
        let content = try await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.frame.contains(point) }) else {
          return nil
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int(area.width * 2)
        config.height = Int(area.height * 2)
        config.showsCursor = false
        image = try await SCScreenshotManager.captureImage(
          contentFilter: filter, configuration: config)
      }
    } catch { return nil }
    let local = CGPoint(x: point.x - area.minX, y: point.y - area.minY)
    if let result = recognize(image, at: local, size: area.size) { return result }
    // Retry tiny/low-resolution text using the same pixels, not a second capture.
    guard
      let context = CGContext(
        data: nil, width: image.width * 2, height: image.height * 2, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
    guard let enlarged = context.makeImage() else { return nil }
    return recognize(enlarged, at: local, size: area.size)
  }
  static func recognize(_ image: CGImage, at point: CGPoint, size: CGSize) -> String? {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US", "zh-Hans"]
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    guard (try? handler.perform([request])) != nil else { return nil }
    var best: (String, Double)?
    for observation in request.results ?? [] {
      guard let line = observation.topCandidates(1).first, line.confidence > 0.25 else { continue }
      let text = line.string
      let spans = text.ranges(of: #/[\p{Latin}\p{M}]+(?:['’\-][\p{Latin}\p{M}]+)*|\p{Han}/#)
      // Accurate Vision recognition can give every token in a punctuation-separated
      // run the same rectangle. Split that box with shaped glyph advances.
      var groups: [(CGRect, [Range<String.Index>])] = []
      for span in spans {
        guard let box = try? line.boundingBox(for: span)?.boundingBox else { continue }
        let rect = CGRect(
          x: box.minX * size.width, y: (1 - box.maxY) * size.height, width: box.width * size.width,
          height: box.height * size.height)
        if let last = groups.last, abs(last.0.minX - rect.minX) < 1,
          abs(last.0.maxX - rect.maxX) < 1
        {
          groups[groups.count - 1].1.append(span)
        } else {
          groups.append((rect, [span]))
        }
      }
      for (rect, ranges) in groups {
        guard rect.insetBy(dx: -3, dy: -3).contains(point), let first = ranges.first,
          let last = ranges.last
        else { continue }
        let glyphs = String(text[first.lowerBound..<last.upperBound])
        let layout = CTLineCreateWithAttributedString(
          NSAttributedString(string: glyphs, attributes: [.font: NSFont.systemFont(ofSize: 16)]))
        let width = CGFloat(CTLineGetTypographicBounds(layout, nil, nil, nil))
        guard width > 0 else { continue }
        let base = first.lowerBound.utf16Offset(in: text)
        func x(_ i: String.Index) -> CGFloat {
          rect.minX + rect.width
            * CTLineGetOffsetForStringIndex(layout, i.utf16Offset(in: text) - base, nil) / width
        }
        for span in ranges {
          let left = x(span.lowerBound)
          let right = x(span.upperBound)
          let dx = max(0, left - point.x, point.x - right)
          let dy = max(0, abs(point.y - rect.midY) - rect.height / 2)
          guard dx <= 2, dy <= 3 else { continue }
          let score =
            dx * 4 + dy * 5 + abs(point.y - rect.midY) + 0.01 * abs(point.x - (left + right) / 2)
          if score < best?.1 ?? .infinity,
            let word = PressLookup.token(text, at: span.lowerBound.utf16Offset(in: text))
          {
            best = (word, score)
          }
        }
      }
    }
    return best?.0
  }
}

import AppKit

@main struct Bench {
  static func main() {
    for (text, words) in [
      ("the average number", ["the", "average", "number"]),
      ("first second third", ["first", "second", "third"]), ("平均 average 数值", ["average"]),
      ("don't well-known test", ["don't", "well-known", "test"]),
      ("alpha,bravo.charlie", ["alpha", "bravo", "charlie"]),
    ] {
      let img = NSImage(size: NSSize(width: 760, height: 160))
      img.lockFocus()
      NSColor.white.setFill()
      NSRect(x: 0, y: 0, width: 760, height: 160).fill()
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black,
      ]
      for (str, y) in [("top line other words", 108), (text, 62), ("some unrelated text", 16)] {
        (str as NSString).draw(at: NSPoint(x: 40, y: y), withAttributes: attrs)
      }
      img.unlockFocus()
      let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
      for w in words {
        let range = (text as NSString).range(of: w)
        let start =
          ((text as NSString).substring(to: range.location) as NSString).size(withAttributes: attrs)
          .width + 40
        let width = (w as NSString).size(withAttributes: attrs).width
        let answers = [0.07, 0.5, 0.93].map { pct in
          PointOCR.recognize(
            cg, at: CGPoint(x: (start + pct * width) / 2, y: 40),
            size: CGSize(width: 380, height: 80)) ?? "nil"
        }
        precondition(answers.allSatisfy { $0 == w }, "OCR mismatch: \(w) → \(answers)")
        print(w, answers)
      }
    }
  }
}

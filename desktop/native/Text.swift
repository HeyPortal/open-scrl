import Foundation
import CoreText

/// Where a text layer's lines and letters sit, so Rust can place the caret exactly where the
/// renderer draws. Offsets count UTF-16 units from the start of the text.
private struct TextMap: Encodable {
    struct Line: Encodable {
        var start: Int, top: CGFloat
        /// The left edge of every letter, then the end of the line.
        var carets: [CGFloat]
    }
    var height, step, size: CGFloat
    /// The widest line's width when nothing wraps.
    var natural: CGFloat
    var lines: [Line] = []
}

/// Passes the layout of a text layer, as flat project JSON, to `receive` as JSON. False if it isn't text.
@_cdecl("studio_text_layout")
public func studioTextLayout(_ json: UnsafePointer<UInt8>, _ length: Int, _ target: UnsafeMutableRawPointer,
                             _ receive: @convention(c) (UnsafeMutableRawPointer, UnsafePointer<UInt8>, Int) -> Void) -> Bool {
    autoreleasepool {
        guard let layer = try? JSONDecoder().decode(Layer.self, from: Data(bytes: json, count: length)), let text = layer.text else { return false }
        let layout = TextLayout.make(text, width: layer.width, height: layer.height)
        var free = text
        (free.autoFit, free.align) = (false, .left)
        let natural = TextLayout.make(free, width: 1_000_000).lines.map(\.width).max() ?? 0
        var map = TextMap(height: max(1, layout.height), step: layout.lineStep, size: layout.fontSize, natural: natural)
        var next = layout.lines.makeIterator(), start = 0
        for paragraph in text.text.components(separatedBy: "\n") {
            let count = paragraph.utf16.count
            var done = 0
            repeat {
                guard let line = next.next() else { break }
                let range = CTLineGetStringRange(line.line)
                map.lines.append(.init(start: start + done, top: line.top, carets: (0...range.length).map {
                    line.x + CTLineGetOffsetForStringIndex(line.line, range.location + $0, nil)
                }))
                done += range.length
            } while done < count
            start += count + 1
        }
        guard let data = try? JSONEncoder().encode(map) else { return false }
        data.withUnsafeBytes { receive(target, $0.baseAddress!.assumingMemoryBound(to: UInt8.self), $0.count) }
        return true
    }
}

import AppKit

private func targets(_ others: UnsafePointer<Double>, _ count: Int) -> [Layer] {
    (0..<count).map { i in
        let o = others + i * 4
        return Layer(id: "\(i)", name: "", x: o[0], y: o[1], width: o[2], height: o[3], content: .image(ImageProperties()))
    }
}
/// Writes each guide and gap as x0, y0, x1, y1 on the slide, and returns how many.
private func write(_ guides: [SnapGuide], _ gaps: [GapMarker], to out: UnsafeMutablePointer<Double>, limit: Int) -> Int {
    let lines = guides.map { $0.orientation == .vertical ? [$0.position, $0.start, $0.position, $0.end] : [$0.start, $0.position, $0.end, $0.position] }
        + gaps.map { $0.axis == .vertical ? [$0.position, $0.start, $0.position, $0.end] : [$0.start, $0.position, $0.end, $0.position] }
    for (i, line) in lines.prefix(limit).enumerated() { for (j, value) in line.enumerated() { out[i * 4 + j] = value } }
    return min(lines.count, limit)
}

@_cdecl("studio_snap")
public func studioSnap(_ m: UnsafePointer<Double>, _ size: UnsafePointer<Double>, _ others: UnsafePointer<Double>, _ count: Int, _ reach: Double,
                       _ by: UnsafeMutablePointer<Double>, _ lines: UnsafeMutablePointer<Double>, _ limit: Int) -> Int {
    let result = Snapping.snap(moving: CGRect(x: m[0], y: m[1], width: m[2], height: m[3]), slide: CGSize(width: size[0], height: size[1]),
                               others: targets(others, count), threshold: reach)
    (by[0], by[1]) = (result.origin.x - m[0], result.origin.y - m[1])
    return write(result.guides, result.gaps, to: lines, limit: limit)
}

@_cdecl("studio_snap_edge")
public func studioSnapEdge(_ e: UnsafePointer<Double>, _ vertical: Bool, _ size: UnsafePointer<Double>, _ others: UnsafePointer<Double>, _ count: Int,
                           _ reach: Double, _ value: UnsafeMutablePointer<Double>, _ lines: UnsafeMutablePointer<Double>, _ limit: Int) -> Int {
    let result = Snapping.snapEdge(e[0], fixed: e[1], orientation: vertical ? .vertical : .horizontal, span: e[2]...max(e[2], e[3]),
                                   slide: CGSize(width: size[0], height: size[1]), others: targets(others, count), threshold: reach)
    if let snapped = result.value { value.pointee = snapped }
    return write(result.guide.map { [$0] } ?? [], result.gaps, to: lines, limit: limit)
}

/// The trackpad's alignment tap.
@MainActor @_cdecl("studio_tap")
public func studioTap() { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }

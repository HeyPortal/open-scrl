import AppKit
import UniformTypeIdentifiers

private let openSCRLLayerType = NSPasteboard.PasteboardType("com.heyportal.openscrl.layer")

private let pasteImageTypes: [NSPasteboard.PasteboardType] = [
    .png,
    .tiff,
    NSPasteboard.PasteboardType(UTType.jpeg.identifier),
    NSPasteboard.PasteboardType(UTType.heic.identifier),
    NSPasteboard.PasteboardType(UTType.gif.identifier),
]

/// Matches `LayerClipboard` in `EditorController+Clipboard.swift` for backwards compatibility.
private struct LayerClipboard: Codable {
    var projectID: String
    var layer: Layer
    var asset: MediaAsset?
}

/// Matches `SelectionClipboard` in `EditorController+Clipboard.swift` verbatim so the prototype
/// and the original Mac app can paste layers and groups into each other.
private struct SelectionClipboard: Codable {
    var projectID: String
    var layers: [Layer]
    var primaryID: String?
    var assets: [MediaAsset]
    var media: [String: Data]
}

private struct CopyPayload: Decodable {
    struct AssetEntry: Decodable {
        var asset: MediaAsset
        var path: String
    }
    var projectID: String
    var primaryID: String?
    var layers: [Layer]
    var assets: [AssetEntry]
}

/// Decodes copied media bytes on demand when rendering a PNG for external apps.
private final class ClipboardImageSource: ImageProviding {
    private let media: [String: Data]
    init(media: [String: Data]) { self.media = media }

    func image(for asset: MediaAsset, pixelEdge: CGFloat) -> CGImage? {
        guard let data = media[asset.id] else { return nil }
        return ImageDecoding.decode(data: data, maxPixel: max(1, Int(pixelEdge.rounded(.up))))
    }
}

private func renderLayerPNG(_ layer: Layer, assets: [MediaAsset], media: [String: Data]) -> Data? {
    let scale = min(1, 4096 / max(1, max(layer.width, layer.height)))
    let w = max(1, Int(layer.width * scale))
    let h = max(1, Int(layer.height * scale))
    guard let cg = ImageDecoding.makeContext(width: w, height: h) else { return nil }
    cg.scaleBy(x: scale, y: scale)
    var flat = layer
    flat.rotation = 0
    flat.opacity = 1
    flat.visible = true
    let byID = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
    let source = ClipboardImageSource(media: media)
    Renderer.drawLayer(flat, origin: .zero, cg: cg, assets: byID, images: source, options: RenderOptions())
    return cg.makeImage().flatMap(ImageDecoding.pngData)
}

private func writeClipboardMedia(_ data: Data, preferredExtension ext: String) -> URL? {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("openscrl-clipboard", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let cleanExt = ext.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    let suffix = cleanExt.isEmpty ? "bin" : cleanExt.lowercased()
    let url = dir.appendingPathComponent("\(UUID().uuidString).\(suffix)")
    guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
    return url
}

private func extensionForUTType(_ identifier: String, fallbackName: String) -> String {
    if let ext = UTType(identifier)?.preferredFilenameExtension, !ext.isEmpty { return ext }
    let fromName = (fallbackName as NSString).pathExtension
    return fromName.isEmpty ? "png" : fromName
}

@MainActor @_cdecl("studio_copy_layers")
public func studioCopyLayers(_ json: UnsafePointer<UInt8>, _ length: Int) -> Bool {
    let raw = Data(bytes: json, count: length)
    guard let payload = try? JSONDecoder().decode(CopyPayload.self, from: raw),
          !payload.layers.isEmpty else { return false }

    var assets: [MediaAsset] = []
    var media: [String: Data] = [:]
    for entry in payload.assets {
        assets.append(entry.asset)
        if !entry.path.isEmpty, let bytes = try? Data(contentsOf: URL(fileURLWithPath: entry.path)) {
            media[entry.asset.id] = bytes
        }
    }

    let clip = SelectionClipboard(
        projectID: payload.projectID,
        layers: payload.layers,
        primaryID: payload.primaryID,
        assets: assets,
        media: media
    )
    guard let encoded = try? JSONEncoder().encode(clip) else { return false }

    let item = NSPasteboardItem()
    item.setData(encoded, forType: openSCRLLayerType)
    if payload.layers.count == 1, let layer = payload.layers.first {
        if let asset = assets.first, let bytes = media[asset.id] {
            item.setData(bytes, forType: NSPasteboard.PasteboardType(asset.contentType))
        }
        if layer.image != nil || layer.shape != nil,
           let png = renderLayerPNG(layer, assets: assets, media: media) {
            item.setData(png, forType: .png)
        }
        if let text = layer.text?.text {
            item.setString(text, forType: .string)
        }
    }
    let pb = NSPasteboard.general
    pb.clearContents()
    return pb.writeObjects([item])
}

@MainActor @_cdecl("studio_read_pasteboard")
public func studioReadPasteboard(
    _ target: UnsafeMutableRawPointer?,
    _ receive: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>, Int) -> Void
) -> Bool {
    let pb = NSPasteboard.general
    var result: [String: Any]?

    if let data = pb.data(forType: openSCRLLayerType) {
        var clip: SelectionClipboard?
        if let decoded = try? JSONDecoder().decode(SelectionClipboard.self, from: data) {
            clip = decoded
        } else if let legacy = try? JSONDecoder().decode(LayerClipboard.self, from: data) {
            let assets = legacy.asset.map { [$0] } ?? []
            var media: [String: Data] = [:]
            if let asset = legacy.asset,
               let bytes = pb.data(forType: NSPasteboard.PasteboardType(asset.contentType)) {
                media[asset.id] = bytes
            }
            clip = SelectionClipboard(
                projectID: legacy.projectID,
                layers: [legacy.layer],
                primaryID: legacy.layer.id,
                assets: assets,
                media: media
            )
        }
        if let clip, !clip.layers.isEmpty,
           let layerData = try? JSONEncoder().encode(clip.layers),
           let layerJSON = try? JSONSerialization.jsonObject(with: layerData) {
            var assetEntries: [[String: Any]] = []
            for asset in clip.assets {
                guard let bytes = clip.media[asset.id],
                      let url = writeClipboardMedia(bytes, preferredExtension: extensionForUTType(asset.contentType, fallbackName: asset.fileName)),
                      let assetData = try? JSONEncoder().encode(asset),
                      let assetJSON = try? JSONSerialization.jsonObject(with: assetData) else { continue }
                assetEntries.append(["asset": assetJSON, "path": url.path])
            }
            var dict: [String: Any] = [
                "kind": "layers",
                "layers": layerJSON,
                "assets": assetEntries,
            ]
            if let primary = clip.primaryID { dict["primaryID"] = primary }
            result = dict
        }
    }

    if result == nil,
       let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
       !urls.isEmpty {
        result = [
            "kind": "files",
            "paths": urls.map(\.path),
        ]
    }

    if result == nil {
        for type in pasteImageTypes {
            guard let raw = pb.data(forType: type) else { continue }
            let isTiff = type == .tiff
            let bytes: Data
            let ext: String
            if isTiff,
               let cg = ImageDecoding.decode(data: raw, maxPixel: nil),
               let png = ImageDecoding.pngData(cg) {
                bytes = png
                ext = "png"
            } else {
                bytes = raw
                ext = extensionForUTType(type.rawValue, fallbackName: "image.png")
            }
            if let url = writeClipboardMedia(bytes, preferredExtension: ext) {
                result = [
                    "kind": "image",
                    "path": url.path,
                    "name": "Pasted Image.\(ext)",
                ]
                break
            }
        }
    }

    if result == nil, let text = pb.string(forType: .string), !text.isEmpty {
        result = [
            "kind": "text",
            "text": text,
        ]
    }

    guard let result,
          let data = try? JSONSerialization.data(withJSONObject: result) else { return false }
    data.withUnsafeBytes { buf in
        if let base = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) {
            receive(target, base, buf.count)
        }
    }
    return true
}

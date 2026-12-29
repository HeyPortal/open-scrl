import Foundation

/// Seamless-carousel helpers: photos that span several slides.
extension EditorController {
    /// How many slides a photo should span to keep its proportions (1 for ordinary photos).
    func slideSpan(for asset: MediaAsset) -> Int {
        // Only true panoramas (at least ~2.4 slides wide) span; ordinary landscape photos are cropped.
        let slides = (asset.width / max(1, asset.height)) / project.format.aspectRatio
        return slides >= 2.4 ? min(Int(slides.rounded()), 20) : 1
    }

    /// A photo layer covering `span` slides starting at the slide's left edge.
    private func spanningLayer(_ asset: MediaAsset, span: Int) -> Layer {
        let f = project.format
        let name = span > 1 ? "Panorama" : asset.mediaKind == .video ? "Video" : asset.mediaKind == .gif ? "Animation" : "Photo"
        return Layer(id: UID.make(), name: name, x: 0, y: 0, width: f.width * Double(span), height: f.height,
                     content: .image(ImageProperties(assetID: asset.id)))
    }

    /// Spreads a photo edge to edge across consecutive slides, adding slides when needed, so a
    /// swipe through the carousel reveals it as one continuous image.
    func spreadAcrossSlides(_ asset: MediaAsset, span requested: Int? = nil) {
        let span = max(2, requested ?? slideSpan(for: asset))
        let start = selectedSlideIndex
        let layer = spanningLayer(asset, span: span)
        perform("Spread Photo Across Slides") { p in
            while p.slides.count < start + span { p.slides.append(.blank()) }
            p.slides[start].layers.append(layer)
        }
        selectLayer(layer.id)
        show("Spread across slides \(start + 1)–\(start + span). Move it to choose what lands on each slide.", style: .success)
    }
}

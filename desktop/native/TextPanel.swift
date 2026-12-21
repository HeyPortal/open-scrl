import AppKit
import SwiftUI

/// The sizes of the original app's text presets. On selected text, they change its size and
/// weight and leave the words alone.
struct TextSize: Identifiable {
    var name, text: String
    var size: Double
    var weight: Int
    var id: String { name }

    static let all: [TextSize] = [
        .init(name: "Big headline", text: "BIG IDEA", size: 200, weight: 800),
        .init(name: "Headline", text: "Your headline", size: 120, weight: 700),
        .init(name: "Subheading", text: "A subheading", size: 64, weight: 500),
        .init(name: "Body", text: "Body text\non multiple lines", size: 36, weight: 400),
        .init(name: "Caption", text: "caption · 2026", size: 24, weight: 400),
    ]
}

/// A look for text, measured from its size and color, so it fits a caption and a headline alike.
struct TextEffect: Identifiable {
    var name: String
    var change: (inout TextProperties, inout Shadow?) -> Void
    var id: String { name }

    /// Clears whatever another effect left, then adds this one.
    func apply(to layer: inout Layer) {
        guard var text = layer.text else { return }
        var shadow: Shadow?
        text.strokeWidth = 0
        text.highlight = nil
        text.fillGradient = nil
        // Hollow letters keep their color in the clear fill.
        if HexColor.isTransparent(text.fill) { text.fill = text.fill.hasPrefix("#") ? solidHex(text.fill) : "#111111" }
        change(&text, &shadow)
        layer.content = .text(text)
        layer.shadow = shadow
    }

    /// Whether a layer already looks like this. Resizing rounds the numbers a little.
    func matches(_ layer: Layer) -> Bool {
        guard let now = layer.text else { return false }
        var made = layer
        apply(to: &made)
        guard let want = made.text else { return false }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(1.5, abs(b) * 0.08) }
        func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }
        guard same(now.fill, want.fill), near(now.strokeWidth, want.strokeWidth), now.fillGradient == want.fillGradient,
              (now.strokeWidth > 0) == (want.strokeWidth > 0), want.strokeWidth == 0 || same(now.stroke, want.stroke) else { return false }
        switch (now.highlight, want.highlight) {
        case (nil, nil): break
        case (let a?, let b?):
            guard a.style == b.style, same(a.color, b.color), near(a.padding, b.padding), near(a.radius, b.radius) else { return false }
        default: return false
        }
        switch (layer.shadow, made.shadow) {
        case (nil, nil): return true
        case (let a?, let b?):
            return same(a.color, b.color) && abs(a.opacity - b.opacity) < 0.02 && near(a.blur, b.blur)
                && near(a.offsetX, b.offsetX) && near(a.offsetY, b.offsetY)
        default: return false
        }
    }

    private static func lift(_ s: Double, _ opacity: Double = 0.5) -> Shadow {
        Shadow(color: "#000000", opacity: opacity, blur: (s * 0.22).rounded(), offsetX: 0, offsetY: (s * 0.07).rounded())
    }

    static let all: [TextEffect] = [
        TextEffect(name: "Plain") { _, _ in },
        TextEffect(name: "Lift") { t, shadow in shadow = lift(t.fontSize, 0.58) },
        TextEffect(name: "Outline") { t, _ in
            t.stroke = contrastingColor(t.fill)
            t.strokeWidth = max(2, (t.fontSize * 0.05).rounded())
        },
        TextEffect(name: "Sticker") { t, shadow in
            t.stroke = contrastingColor(t.fill)
            t.strokeWidth = max(3, (t.fontSize * 0.1).rounded())
            shadow = lift(t.fontSize, 0.4)
        },
        TextEffect(name: "Pop") { t, shadow in
            let d = max(2, (t.fontSize * 0.065).rounded())
            shadow = Shadow(color: contrastingColor(t.fill), opacity: 1, blur: 0, offsetX: d, offsetY: d)
        },
        TextEffect(name: "Hollow") { t, _ in
            // The color stays in the clear fill, for the next effect.
            t.stroke = solidHex(t.fill)
            t.strokeWidth = max(1, (t.fontSize * 0.018 * 10).rounded() / 10)
            t.fill = t.stroke + "00"
        },
        TextEffect(name: "Neon") { t, shadow in
            let c = HexColor.components(t.fill) ?? (1, 1, 1, 1)
            let vivid = max(c.r, c.g, c.b) - min(c.r, c.g, c.b) > 0.25
            if !vivid { t.fill = "#ffffff" }
            shadow = Shadow(color: vivid ? t.fill : "#ff4fd8", opacity: 1, blur: (t.fontSize * 0.35).rounded(), offsetX: 0, offsetY: 0)
        },
        TextEffect(name: "Pills") { t, _ in
            t.highlight = TextHighlight(style: .lines, color: contrastingColor(t.fill), padding: (t.fontSize * 0.28).rounded(),
                                        radius: (t.fontSize * 0.2).rounded())
        },
        TextEffect(name: "Glass") { t, shadow in
            t.highlight = TextHighlight(style: .lines, color: contrastingColor(t.fill) == "#ffffff" ? "#ffffffcc" : "#000000a6",
                                        padding: (t.fontSize * 0.28).rounded(), radius: (t.fontSize * 0.22).rounded())
            shadow = lift(t.fontSize, 0.25)
        },
        TextEffect(name: "Card") { t, shadow in
            t.highlight = TextHighlight(style: .box, color: contrastingColor(t.fill) == "#ffffff" ? "#f5f4f0" : "#111827",
                                        padding: (t.fontSize * 0.4).rounded(), radius: (t.fontSize * 0.12).rounded())
            shadow = lift(t.fontSize, 0.22)
        },
        TextEffect(name: "Marker") { t, _ in
            t.fill = "#111111"
            t.highlight = TextHighlight(style: .lines, color: "#fde047", padding: (t.fontSize * 0.16).rounded(), radius: (t.fontSize * 0.03).rounded())
        },
        TextEffect(name: "Sunset") { t, _ in
            t.fillGradient = Gradient(type: .linear, angle: 100, stops: [
                GradientStop(offset: 0, color: "#fbbf24"), GradientStop(offset: 0.5, color: "#fb7185"), GradientStop(offset: 1, color: "#a78bfa"),
            ])
        },
    ]
}

/// A headline and a line under it, in fonts that go together.
private struct TextPair: Identifiable {
    var name: String
    var title, detail: TextProperties
    var id: String { name }

    private static func text(_ words: String, _ family: String, _ size: Double, _ weight: Int, italic: Bool = false, spacing: Double = 0,
                             line: Double = 1.15) -> TextProperties {
        TextProperties(text: words, fontFamily: family, fontSize: size, fontWeight: weight, italic: italic, letterSpacing: spacing, lineHeight: line)
    }
    static let all: [TextPair] = [
        TextPair(name: "Editorial", title: text("The Headline", "New York", 124, 700), detail: text("A line that sets the scene", "system-ui", 38, 400)),
        TextPair(name: "Street", title: text("LOUD", "Futura", 190, 800, spacing: 6), detail: text("AND A LITTLE MORE", "Helvetica Neue", 34, 500, spacing: 8)),
        TextPair(name: "Warm", title: text("Golden Hour", "Georgia", 120, 400, italic: true), detail: text("SUMMER 2026", "Avenir Next", 32, 500, spacing: 10)),
        TextPair(name: "Friendly", title: text("Hey there!", "SF Pro Rounded", 140, 800), detail: text("Swipe for the good part", "SF Pro Rounded", 40, 500)),
    ]
}

struct StudioTextSidebar: View {
    var model: StudioModel

    private let quarters = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)
    private let halves = Array(repeating: GridItem(.flexible(), spacing: 6), count: 2)

    private var selected: [StudioState.LayerInfo] { model.selectedLayers.filter { $0.kind == "text" && $0.style?.text != nil } }

    /// What new text looks like, before a preset or an effect changes it.
    private static func fresh(_ words: String = "Your text", fill: String = "#111111") -> Layer {
        Layer(id: "new", name: "Text", x: 0, y: 0, width: 600, height: 120, content: .text(TextProperties(text: words, fill: fill)))
    }

    var body: some View {
        let chosen = selected
        let editing = !chosen.isEmpty
        let locked = editing && chosen.allSatisfy(\.locked)
        let note = editing ? "Applies to selected text" : "Click to add"

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PanelTitle(title: "Text")
                Button { model.send("addText") } label: {
                    Label("Add Text Box", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)

                if let first = chosen.first(where: { $0.id == model.state.selected }) ?? chosen.first {
                    TextBoxCard(model: model, layers: chosen, first: first, locked: locked)
                }

                PanelSection(title: "Styles", note: note, applies: editing) {
                    VStack(spacing: 6) {
                        ForEach(TextSize.all) { size in sizeTile(size, chosen) }
                    }
                }
                .disabled(locked)

                PanelSection(title: "Effects", note: note, applies: editing) {
                    LazyVGrid(columns: quarters, spacing: 6) {
                        ForEach(TextEffect.all) { effect in effectTile(effect, chosen) }
                    }
                }
                .disabled(locked)

                let used = usedStyles(leaving: chosen)
                if !used.isEmpty {
                    PanelSection(title: "In This Carousel", note: note, applies: editing) {
                        LazyVGrid(columns: halves, spacing: 6) {
                            ForEach(Array(used.enumerated()), id: \.offset) { _, layer in usedTile(layer, chosen) }
                        }
                    }
                    .disabled(locked)
                }

                PanelSection(title: "Fonts", note: note, applies: editing) {
                    LazyVGrid(columns: halves, spacing: 6) {
                        ForEach(FontCatalog.suggested, id: \.self) { family in fontTile(family, chosen) }
                    }
                    Menu("All Fonts") {
                        ForEach(FontCatalog.installedFamilies, id: \.self) { family in
                            Button(family) { use(chosen) { $0.text?.fontFamily = family } }
                        }
                    }
                    .controlSize(.small)
                }
                .disabled(locked)

                PanelSection(title: "Pairs", note: "Click to add") {
                    LazyVGrid(columns: halves, spacing: 6) {
                        ForEach(TextPair.all) { pair in pairTile(pair) }
                    }
                }

                PanelTip(text: "Double-click text on the canvas, or press Return, to edit it in place.", symbol: "lightbulb")
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }

    /// Changes the selected text, or adds new text that looks this way.
    private func use(_ chosen: [StudioState.LayerInfo], words: String = "Your text", _ change: (inout Layer) -> Void) {
        guard chosen.isEmpty else { return model.restyle(chosen, change) }
        func values(_ fill: String) -> [String: Any] {
            var layer = Self.fresh(words, fill: fill)
            change(&layer)
            var all = encodeJSONValue(layer) as? [String: Any] ?? [:]
            for key in ["id", "kind", "name", "x", "y", "width", "height"] { all[key] = nil }
            return all
        }
        model.send("addText", ["values": values("#111111"), "dark": values("#ffffff")])
    }

    // MARK: Tiles

    private func sizeTile(_ size: TextSize, _ chosen: [StudioState.LayerInfo]) -> some View {
        let on = !chosen.isEmpty && chosen.allSatisfy { $0.textProperties.fontSize == size.size && $0.textProperties.fontWeight == size.weight }
        return Button {
            use(chosen, words: size.text) {
                $0.text?.fontSize = size.size
                $0.text?.fontWeight = size.weight
            }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(size.text.components(separatedBy: "\n")[0])
                    .font(.system(size: max(13, min(size.size / 6, 28)), weight: Self.weight(size.weight)))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("\(Int(size.size))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
        .buttonStyle(PanelTileStyle(selected: on))
        .help("\(size.name) · \(Int(size.size)) px")
        .accessibilityLabel("\(size.name), \(Int(size.size)) pixels")
    }

    private static func weight(_ css: Int) -> Font.Weight {
        switch css {
        case ..<450: .regular
        case ..<550: .medium
        case ..<750: .bold
        default: .heavy
        }
    }

    private func effectTile(_ effect: TextEffect, _ chosen: [StudioState.LayerInfo]) -> some View {
        // Shown on the selected text's own font and color.
        var sample = Self.fresh("Aa")
        if let props = chosen.first?.style?.text {
            sample.text?.fontFamily = props.fontFamily
            sample.text?.fontWeight = props.fontWeight
            sample.text?.italic = props.italic
            sample.text?.fill = props.fill
        }
        effect.apply(to: &sample)
        let on = !chosen.isEmpty && chosen.allSatisfy { $0.style.map(effect.matches) ?? false }
        return Button {
            use(chosen) { effect.apply(to: &$0) }
        } label: {
            VStack(spacing: 3) {
                TextArt(layer: sample, size: CGSize(width: 230, height: 170), points: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(effect.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(PanelTileStyle(selected: on, padding: 3))
        .help("\(effect.name) text")
    }

    private func fontTile(_ family: String, _ chosen: [StudioState.LayerInfo]) -> some View {
        let on = !chosen.isEmpty && chosen.allSatisfy { $0.textProperties.fontFamily == family }
        let name = family == FontCatalog.systemFamily ? "System" : FontCatalog.displayName(family)
        return Button {
            use(chosen) { $0.text?.fontFamily = family }
        } label: {
            Text(name)
                .font(Font(FontResolver.font(family: family, weight: 500, italic: false, size: 13)))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(height: 18)
        }
        .buttonStyle(PanelTileStyle(selected: on, padding: 5))
        .help(FontCatalog.displayName(family))
    }

    /// The other text styles on the slides, most used first.
    private func usedStyles(leaving chosen: [StudioState.LayerInfo]) -> [Layer] {
        func bare(_ layer: Layer) -> Layer {
            var out = Layer(id: "used", name: "", x: 0, y: 0, width: 0, height: 0, content: layer.content)
            out.text?.text = ""
            out.text?.align = .center
            out.text?.autoFit = false
            out.shadow = layer.shadow
            return out
        }
        var counts: [Layer: Int] = [:]
        for layer in model.layers {
            if let style = layer.style, style.text != nil { counts[bare(style), default: 0] += 1 }
        }
        let own = Set(chosen.compactMap { $0.style.map(bare) })
        let found = counts.filter { own.count != 1 || !own.contains($0.key) }
        return found.sorted { a, b in
            let (x, y) = (a.key.text!, b.key.text!)
            return (a.value, x.fontSize, x.fontFamily, x.fill) > (b.value, y.fontSize, y.fontFamily, y.fill)
        }.prefix(6).map(\.key)
    }

    private func usedTile(_ style: Layer, _ chosen: [StudioState.LayerInfo]) -> some View {
        let props = style.text!
        var sample = style
        sample.text?.text = "Aa"
        let scale = 96 / max(1, props.fontSize)
        sample.text?.fontSize = 96
        sample.text?.letterSpacing *= scale
        sample.text?.strokeWidth *= scale
        sample.text?.highlight?.padding *= scale
        sample.text?.highlight?.radius *= scale
        sample.shadow?.blur *= scale
        sample.shadow?.offsetX *= scale
        sample.shadow?.offsetY *= scale
        return Button {
            use(chosen) { layer in
                guard var next = style.text, let old = layer.text else { return }
                (next.text, next.align, next.autoFit) = (old.text, old.align, old.autoFit)
                layer.text = next
                layer.shadow = style.shadow
            }
        } label: {
            HStack(spacing: 6) {
                TextArt(layer: sample, size: CGSize(width: 190, height: 150), points: 42)
                    .frame(width: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(props.fontFamily == FontCatalog.systemFamily ? "System" : FontCatalog.displayName(props.fontFamily))
                        .font(.caption).lineLimit(1)
                    Text("\(Int(props.fontSize.rounded())) px").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(PanelTileStyle(padding: 4))
        .help("Use this text style")
    }

    private func pairTile(_ pair: TextPair) -> some View {
        Button { add(pair) } label: {
            VStack(spacing: 3) {
                Text(pair.title.text)
                    .font(Font(FontResolver.font(family: pair.title.fontFamily, weight: pair.title.fontWeight, italic: pair.title.italic, size: 17)))
                Text(pair.detail.text)
                    .font(Font(FontResolver.font(family: pair.detail.fontFamily, weight: pair.detail.fontWeight, italic: false, size: 8)))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(height: 40)
        }
        .buttonStyle(PanelTileStyle())
        .help("Add the \(pair.name) pair")
        .accessibilityLabel("\(pair.name) pair")
    }

    private func add(_ pair: TextPair) {
        let f = model.canvasFormat
        // The sizes are for a slide 1080 pixels wide.
        let k = f.width / 1080
        func item(_ props: TextProperties, y: Double, height: Double) -> [String: Any] {
            var layer = Self.fresh()
            layer.text = props
            layer.text?.fontSize = props.fontSize * k
            layer.text?.letterSpacing = props.letterSpacing * k
            return ["kind": "text", "name": props === pair.title ? "Headline" : "Subheading", "contrast": true,
                    "frame": [f.width * 0.1, y, f.width * 0.8, height], "values": encodeJSONValue(layer) ?? [:]]
        }
        let big = pair.title.fontSize * pair.title.lineHeight * k, small = pair.detail.fontSize * pair.detail.lineHeight * k
        let top = (f.height - big - small - 16 * k) / 2
        model.send("addLayers", ["group": true, "layers": [
            item(pair.title, y: top, height: big), item(pair.detail, y: top + big + 16 * k, height: small),
        ]])
    }
}

private func === (a: TextProperties, b: TextProperties) -> Bool { a == b }

/// Text in the middle of a tile that it stands out from.
private struct TextArt: View {
    var layer: Layer
    var size: CGSize
    var points: Double

    var body: some View {
        let fill = layer.text?.fill ?? "#111111"
        let light = HexColor.luminance(solidHex(fill)) > 0.55 && layer.text?.highlight == nil
        Group {
            if let art = LayerArt.image([placed], size: size, points: points) {
                Image(decorative: art, scale: 2).resizable().aspectRatio(contentMode: .fit)
            } else {
                Color.clear.aspectRatio(size.width / size.height, contentMode: .fit)
            }
        }
        .background(light ? Color(white: 0.28) : Color(white: 0.74))
    }

    private var placed: Layer {
        var out = layer
        let h = (layer.text?.fontSize ?? 96) * (layer.text?.lineHeight ?? 1.15)
        (out.x, out.width, out.y, out.height) = (0, size.width, (size.height - h) / 2, h)
        out.text?.align = .center
        return out
    }
}

/// The text box controls: how the box gets its size, and where it and its text go.
private struct TextBoxCard: View {
    var model: StudioModel
    var layers: [StudioState.LayerInfo]
    var first: StudioState.LayerInfo
    var locked: Bool

    var body: some View {
        let props = first.textProperties
        let box = model.state.textBox ?? (props.autoFit ? "shrink" : "fixed")
        let format = model.canvasFormat
        let ids = layers.map(\.id)

        PanelCard(title: layers.count > 1 ? "\(layers.count) Text Boxes" : "Text Box", symbol: "character.textbox", locked: locked) {
            VStack(alignment: .leading, spacing: 4) {
                Picker("Box", selection: Binding(get: { box }, set: { model.send("textBox", ["value": $0]) })) {
                    Text("Fits Text").tag("auto")
                    Text("Fixed").tag("fixed")
                    Text("Shrinks").tag("shrink")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(box == "auto" ? "The box grows with its text."
                    : box == "shrink" ? "Text gets smaller to stay inside its box." : "Text wraps at the sides of the box.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if box != "auto" {
                StudioSlider(title: "Width", value: min(1, first.width / format.width), range: 0.1...1,
                             display: { "\(Int(($0 * 100).rounded()))% of slide" },
                             onChange: { v in model.send("textWidth", ["layers": ids, "value": (v * 100).rounded() / 100 * format.width]) })
            }

            HStack(spacing: 8) {
                Picker("Alignment", selection: Binding(get: { props.align }, set: { align in model.restyle(layers) { $0.text?.align = align } })) {
                    Image(systemName: "text.alignleft").accessibilityLabel("Align Left").tag(TextAlignment.left)
                    Image(systemName: "text.aligncenter").accessibilityLabel("Center").tag(TextAlignment.center)
                    Image(systemName: "text.alignright").accessibilityLabel("Align Right").tag(TextAlignment.right)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Menu {
                    Button("UPPERCASE") { recase { $0.localizedUppercase } }
                    Button("Title Case") { recase { $0.localizedCapitalized } }
                    Button("lowercase") { recase { $0.localizedLowercase } }
                } label: {
                    Image(systemName: "textformat.characters")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Change case")
                .accessibilityLabel("Change case")
            }

            let color = hollow(props) ? props.stroke : props.fill
            ColorRow(colors: colors, current: props.fillGradient == nil ? color : nil) { hex in paint(hex) }
            HStack {
                ColorPicker("Color", selection: hexColorBinding(color) { hex in paint(hex) }, supportsOpacity: !hollow(props)).labelsHidden()
                Button("Make Readable", systemImage: "circle.lefthalf.filled") { model.send("readable", ["layers": ids]) }
                    .help("White or black, whichever stands out from what’s behind")
                Spacer(minLength: 0)
            }
            .controlSize(.small)

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Place on Slide").font(.callout)
                    Text("Keeps a margin at the edges.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                let at = place(format)
                FocalPointGrid(x: at.x, y: at.y) { point in
                    model.send("moveTo", ["layers": ids, "x": point.x + 0.5, "y": point.y + 0.5, "margin": margin(format)])
                }
            }

            if others.isEmpty == false {
                Menu("Use on All Text") {
                    Button("Font") { match { $0.text?.fontFamily = $1.fontFamily } }
                    Button("Color") { match { $0.text?.fill = $1.fill; $0.text?.fillGradient = $1.fillGradient } }
                    Button("Font, Color and Effect") {
                        let shadow = first.shadow
                        match { layer, from in
                            let k = (layer.text?.fontSize ?? 1) / max(1, from.fontSize)
                            layer.text?.fontFamily = from.fontFamily
                            layer.text?.italic = from.italic
                            layer.text?.fill = from.fill
                            layer.text?.fillGradient = from.fillGradient
                            layer.text?.stroke = from.stroke
                            layer.text?.strokeWidth = (from.strokeWidth * k * 10).rounded() / 10
                            layer.text?.highlight = from.highlight.map {
                                TextHighlight(style: $0.style, color: $0.color, padding: ($0.padding * k).rounded(), radius: ($0.radius * k).rounded())
                            }
                            layer.shadow = shadow.map {
                                Shadow(color: $0.color, opacity: $0.opacity, blur: ($0.blur * k).rounded(),
                                       offsetX: ($0.offsetX * k).rounded(), offsetY: ($0.offsetY * k).rounded())
                            }
                        }
                    }
                }
                .controlSize(.small)
                .help("Changes the other \(others.count) text boxes in this carousel")
            }
        }
    }

    private var others: [StudioState.LayerInfo] {
        let ids = Set(layers.map(\.id))
        return model.layers.filter { $0.kind == "text" && !ids.contains($0.id) && !$0.locked }
    }
    private func match(_ change: (inout Layer, TextProperties) -> Void) {
        let from = first.textProperties
        model.restyle(others) { change(&$0, from) }
    }

    private var colors: [String] {
        var out = ["#ffffff", "#111111"]
        for hex in model.usedColors() + ["#fde047", "#fb7185", "#f97316", "#34d399", "#60a5fa", "#7c5cff"]
        where !out.contains(hex) && out.count < 8 { out.append(hex) }
        return out
    }
    private func hollow(_ props: TextProperties) -> Bool { props.strokeWidth > 0 && HexColor.isTransparent(props.fill) }
    private func paint(_ hex: String) {
        model.restyle(layers) { layer in
            if let props = layer.text, hollow(props) {
                layer.text?.stroke = solidHex(hex)
                layer.text?.fill = solidHex(hex) + "00"
            } else {
                layer.text?.fill = hex
            }
            layer.text?.fillGradient = nil
        }
    }
    private func recase(_ change: (String) -> String) {
        model.restyle(layers) { layer in
            if let words = layer.text?.text { layer.text?.text = change(words) }
        }
    }

    private func margin(_ format: CanvasFormat) -> Double { (min(format.width, format.height) * 0.06).rounded() }
    /// Where the box is now, if that is one of the nine places.
    private func place(_ format: CanvasFormat) -> CGPoint {
        guard layers.count == 1, first.rotation == 0 else { return CGPoint(x: 9, y: 9) }
        let m = margin(format)
        func at(_ start: Double, _ size: Double, _ full: Double) -> Double {
            for spot in [0, 0.5, 1] where abs(m + spot * (full - 2 * m - size) - start) < 1 { return spot - 0.5 }
            return 9
        }
        return CGPoint(x: at(first.x, first.width, format.width), y: at(first.y, first.height, format.height))
    }
}

import SwiftUI

/// Design tab for several selected layers, matching `Editor/Inspector/SelectionInspector.swift`.
struct MultiSelectionInspectorView: View {
    var layers: [StudioState.LayerInfo]
    var slideLayers: [StudioState.LayerInfo]
    var send: (String, [String: Any]) -> Void

    @State private var alignToSlide = false
    @State private var keepRatio = true

    private var unionBounds: CGRect {
        layers.reduce(nil as CGRect?) { acc, layer in
            let rect = CGRect(x: layer.x, y: layer.y, width: layer.width, height: layer.height)
            let next = Geometry.rotatedBounds(of: rect, degrees: layer.rotation)
            return acc.map { $0.union(next) } ?? next
        } ?? .zero
    }

    /// Number of units for alignment/distribution (groups count as one unit).
    private var unitCount: Int {
        var seenGroups = Set<String>()
        var count = 0
        for layer in layers {
            if let group = layer.style?.groupID {
                if seenGroups.insert(group).inserted { count += 1 }
            } else {
                count += 1
            }
        }
        return count
    }

    private var canBringForward: Bool {
        let ids = Set(layers.map(\.id))
        guard let top = slideLayers.lastIndex(where: { ids.contains($0.id) }) else { return false }
        return slideLayers.indices.contains(top + 1)
    }

    private var canSendBackward: Bool {
        let ids = Set(layers.map(\.id))
        guard let bottom = slideLayers.firstIndex(where: { ids.contains($0.id) }) else { return false }
        return bottom > 0
    }

    private var isOneGroup: Bool {
        unitCount == 1 && Set(layers.compactMap { $0.style?.groupID }).count == 1
    }

    private var isBlendGroup: Bool {
        isOneGroup && layers.allSatisfy { $0.style?.groupKind == .blend }
    }

    private var canGroupNow: Bool {
        guard layers.count >= 2 else { return false }
        return !isOneGroup
    }

    private var canUngroup: Bool {
        layers.contains { $0.style?.groupID != nil }
    }

    var body: some View {
        let bounds = unionBounds
        let units = unitCount
        let allLocked = layers.allSatisfy(\.locked)
        let allVisible = layers.allSatisfy(\.visible)

        Form {
            Section { header(bounds: bounds, allLocked: allLocked, allVisible: allVisible) }

            if !isBlendGroup, layers.count == 2,
               layers[0].isMedia, layers[1].isMedia,
               layers[0].visible, layers[1].visible,
               layers[0].style?.groupKind != .blend, layers[1].style?.groupKind != .blend {
                let firstAsset = layers[0].style?.image?.assetID
                let secondAsset = layers[1].style?.image?.assetID
                let ready = firstAsset != secondAsset
                let moving = firstAsset == nil || secondAsset == nil
                Section(moving ? "Move Photo" : "Swap Photos") {
                    Button(moving ? "Move Photo" : "Swap Photos", systemImage: moving ? "arrow.right" : "arrow.left.arrow.right") {
                        send("swapPhotos", ["source": layers[0].id, "target": layers[1].id])
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(!ready)
                    Text(ready
                         ? (moving ? "The photo moves to the empty frame. Frame sizes and styling stay put." : "Each photo takes the other’s place. Frame sizes and styling stay put.")
                         : "Choose two photo frames with at least one photo and different contents.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if isBlendGroup {
                BlendGroupSections(members: layers, send: send)
            } else {
                Section {
                    HStack(spacing: 8) {
                        Button { send("group", [:]) } label: {
                            Label("Group", systemImage: "square.on.square.dashed")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(!canGroupNow)
                        .help("Group (⌘G)")
                        Button { send("ungroup", [:]) } label: {
                            Label("Ungroup", systemImage: "square.on.square.squareshape.controlhandles")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(!canUngroup)
                        .help("Ungroup (⇧⌘G)")
                    }
                    .controlSize(.large)
                    Text(isOneGroup
                         ? "Moves, scales and stacks as one. Double-click a layer on the canvas to edit it on its own."
                         : "Group these to move, scale and stack them as one.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Group")
                }
            }

            Section {
                if units >= 2 {
                    Picker("Align To", selection: $alignToSlide) {
                        Text("Each Other").tag(false)
                        Text("Slide").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                let toSlide = units < 2 || alignToSlide
                ControlGroup {
                    alignButton("Align Left", "align.horizontal.left", "left", toSlide)
                    alignButton("Align Centers", "align.horizontal.center", "center", toSlide)
                    alignButton("Align Right", "align.horizontal.right", "right", toSlide)
                    alignButton("Align Top", "align.vertical.top", "top", toSlide)
                    alignButton("Align Middles", "align.vertical.center", "middle", toSlide)
                    alignButton("Align Bottom", "align.vertical.bottom", "bottom", toSlide)
                }
                .labelStyle(.iconOnly)
                .disabled(allLocked)

                ControlGroup {
                    Button { send("distribute", ["value": "horizontal"]) } label: {
                        Label("Space Across", systemImage: "distribute.horizontal.center")
                    }
                    .help("Even horizontal spacing")
                    Button { send("distribute", ["value": "vertical"]) } label: {
                        Label("Space Down", systemImage: "distribute.vertical.center")
                    }
                    .help("Even vertical spacing")
                }
                .disabled(units < 3 || allLocked)

                if units < 3 {
                    Text("Select three or more to space them evenly.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("Align")
                    if units < 2 {
                        Spacer()
                        Text("To Slide").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section("Position & Size") {
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        StudioNumberField(label: "X", value: bounds.minX) { next in
                            send("moveSelection", ["dx": next - bounds.minX, "dy": 0])
                        }
                        StudioNumberField(label: "Y", value: bounds.minY) { next in
                            send("moveSelection", ["dx": 0, "dy": next - bounds.minY])
                        }
                        Color.clear.frame(width: 18, height: 1)
                    }
                    GridRow {
                        StudioNumberField(label: "W", value: bounds.width, range: 1...100_000) { next in
                            resize(from: bounds, width: next)
                        }
                        StudioNumberField(label: "H", value: bounds.height, range: 1...100_000) { next in
                            resize(from: bounds, height: next)
                        }
                        Button { keepRatio.toggle() } label: {
                            Image(systemName: "link")
                                .foregroundStyle(keepRatio ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        }
                        .buttonStyle(.borderless)
                        .help(keepRatio ? "Proportions locked" : "Lock proportions")
                    }
                }
                .disabled(allLocked)

                let opacity = layers.first?.opacity ?? 1
                let mixed = layers.contains { abs($0.opacity - opacity) > 0.001 }
                StudioSlider(
                    title: "Opacity",
                    value: opacity,
                    range: 0...1,
                    display: { v in mixed ? "Mixed" : "\(Int((v * 100).rounded()))%" },
                    onChange: { v in send("opacitySelection", ["value": v]) }
                )
            }

            Section("Arrange") {
                ControlGroup {
                    arrangeButton("Send to Back", "square.3.layers.3d.bottom.filled", "back", "⌥⌘[", enabled: canSendBackward)
                    arrangeButton("Send Backward", "square.2.layers.3d.bottom.filled", "backward", "⌘[", enabled: canSendBackward)
                    arrangeButton("Bring Forward", "square.2.layers.3d.top.filled", "forward", "⌘]", enabled: canBringForward)
                    arrangeButton("Bring to Front", "square.3.layers.3d.top.filled", "front", "⌥⌘]", enabled: canBringForward)
                }
                .labelStyle(.iconOnly)
            }
        }
        .formStyle(.grouped)
    }

    private func header(bounds: CGRect, allLocked: Bool, allVisible: Bool) -> some View {
        let kinds = Set(layers.map(pluralKind))
        let noun = kinds.count == 1 ? (kinds.first ?? "Layers") : "Layers"
        let symbol = isBlendGroup ? "photo.stack" : isOneGroup ? "square.on.square.dashed" : "square.stack.3d.up"
        let title = isBlendGroup ? "Blend Group · \(layers.count) Photos" : isOneGroup ? "Group of \(layers.count)" : "\(layers.count) \(noun)"
        return HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.tint.opacity(0.15)))

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline)
                Text("\(Int(bounds.width.rounded())) × \(Int(bounds.height.rounded()))\(allLocked ? " · Locked" : "")")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button { send("lock", [:]) } label: {
                Image(systemName: allLocked ? "lock.fill" : "lock.open")
                    .foregroundStyle(allLocked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.borderless)
            .help(allLocked ? "Unlock all (⇧⌘L)" : "Lock all (⇧⌘L)")

            Button { send("hide", [:]) } label: {
                Image(systemName: allVisible ? "eye" : "eye.slash")
                    .foregroundStyle(allVisible ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            }
            .buttonStyle(.borderless)
            .help(allVisible ? "Hide all (⇧⌘H)" : "Show all (⇧⌘H)")

            Menu {
                Button("Duplicate", systemImage: "plus.square.on.square") { send("duplicate", [:]) }
                Button("Copy", systemImage: "document.on.document") { send("copy", [:]) }
                Button("Cut", systemImage: "scissors") { send("cut", [:]) }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) { send("delete", [:]) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
    }

    private func pluralKind(_ layer: StudioState.LayerInfo) -> String {
        switch layer.kind {
        case "image", "video": "Photos"
        case "text": "Text Boxes"
        case "shape": "Shapes"
        default: "Layers"
        }
    }

    private func alignButton(_ title: String, _ symbol: String, _ edge: String, _ toSlide: Bool) -> some View {
        Button { send("align", ["value": edge, "toSlide": toSlide]) } label: {
            Label(title, systemImage: symbol)
        }
        .help(toSlide ? "\(title) on the slide" : title)
    }

    private func arrangeButton(_ title: String, _ symbol: String, _ dir: String, _ shortcut: String, enabled: Bool) -> some View {
        Button { send("order", ["value": dir]) } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(!enabled)
        .help("\(title) (\(shortcut))")
    }

    private func resize(from: CGRect, width: Double? = nil, height: Double? = nil) {
        guard from.width > 0, from.height > 0 else { return }
        var to = from
        if let width {
            to.size.width = max(1, width)
            if keepRatio { to.size.height = to.width * from.height / from.width }
        }
        if let height {
            to.size.height = max(1, height)
            if keepRatio { to.size.width = to.height * from.width / from.height }
        }
        send("resizeSelection", [
            "from": [from.minX, from.minY, from.width, from.height],
            "to": [to.minX, to.minY, to.width, to.height],
        ])
    }
}

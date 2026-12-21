import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One join's settings, matching `Editor/Inspector/SeamBlendSection.swift`.
struct SeamBlendSections: View {
    var layer: StudioState.LayerInfo
    var isGroupJoin = false
    var send: (String, [String: Any]) -> Void

    @State private var showsMatchDetails = false

    private var model: StudioModel { .shared }
    private var blend: SeamBlend? { layer.imageProperties.seamBlend }
    private var target: StudioState.LayerInfo? {
        blend.flatMap { blend in model.layers.first { $0.id == blend.targetLayerID } }
    }
    private var candidates: [StudioState.LayerInfo] {
        model.state.blendsWith.compactMap { id in model.layers.first { $0.id == id } }
    }
    private var matching: Bool { model.state.matching.contains(layer.id) }
    /// Whether the match was made for the photos as they are now.
    private var isMatched: Bool {
        guard let blend, let analysis = blend.analysis, let photo = layer.style, let under = target?.style else { return false }
        return analysis.matches(photo, under, edge: blend.edge)
    }

    var body: some View {
        Group {
            Section("Seam Blend") {
                if isGroupJoin {
                    LabeledContent("Blends with", value: target?.name ?? "No join")
                } else {
                    partner
                }
                if let blend { look(blend) } else { empty }
            }
            if let blend {
                Section("Seam Shape") { shape(blend) }
                Section("Seam Edge") { edge(blend) }
                Section("Photo Aware") { aware(blend) }
                Section("Match") { match(blend) }
            }
        }
        .disabled(layer.locked || matching)
    }

    // MARK: Sections

    private var partner: some View {
        let candidates = candidates
        return Picker("Blend with", selection: Binding(
            get: { blend?.targetLayerID ?? "" },
            set: { send("blendWith", ["layer": layer.id, "target": $0]) }
        )) {
            Text("None").tag("")
            ForEach(candidates) { Text($0.name).tag($0.id) }
            if let target, !candidates.contains(where: { $0.id == target.id }) { Text(target.name).tag(target.id) }
        }
    }

    @ViewBuilder private var empty: some View {
        if candidates.isEmpty {
            caption("Add a second photo or video to this slide to blend their seam.")
        } else {
            Button("Blend with Nearest Layer", systemImage: "square.on.square") { send("blend", [:]) }
                .controlSize(.small)
            caption("Blend only the join between two layers. Touching layers get a small overlap automatically.")
        }
    }

    @ViewBuilder private func look(_ blend: SeamBlend) -> some View {
        Picker("Blend Style", selection: setting("style", blend.style)) {
            ForEach(SeamStyle.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if !blend.isRefined {
            caption("This blend keeps its original look until you edit it.")
        } else {
            caption(blend.style == .automatic ? "Automatic: \(blend.resolvedStyle.title). Choose a style to override the match." :
                    blend.style == .seamless ? "Aligns shared detail and matches colors for a continuous scene." :
                    "Mixes different scenes with a soft, layered transition.")
        }
        slider("Width", "width", blend.width, 1...max(2, min(1024, blend.edge.isHorizontal ? layer.width : layer.height)), pixels)
        slider("Position", "position", blend.position, 0...1, percent)
    }

    @ViewBuilder private func shape(_ blend: SeamBlend) -> some View {
        let id = layer.id
        let current = SeamShapePreset.allCases.first { $0.matches(blend) }
        HStack(spacing: 4) {
            ForEach(SeamShapePreset.allCases) { preset in
                Button { send("blendShape", ["layer": id, "value": preset.rawValue]) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: preset.systemImage).font(.body).frame(height: 18)
                        Text(preset.title).font(.caption2).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                    .background(current == preset ? Color.accentColor.opacity(0.18) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.borderless)
                .help("\(preset.title) seam")
                .accessibilityLabel("\(preset.title) seam")
                .accessibilityAddTraits(current == preset ? .isSelected : [])
            }
        }
        slider("Tilt", "tilt", blend.tilt, -1...1, percent)
        slider("Curve", "curve", blend.curve, -1...1, percent)
        slider("Wave", "wave", blend.wave, 0...1, percent)
        if blend.wave > 0 {
            slider("Waves", "waveCount", blend.waveCount, 0.5...8, step: 0.5) { $0.formatted(.number.precision(.fractionLength(0...1))) }
        }
        slider("Taper", "taper", blend.taper, -0.9...0.9, percent)
        let canMove = layer.blend?.canOverlap ?? false
        StudioSlider(title: "Overlap", value: layer.blend?.overlap ?? 0, range: 0.05...0.8, display: percent,
                     onChange: { send("blendOverlap", ["layer": id, "value": $0]) },
                     onEnd: { send("blendOverlapEnd", ["layer": id]) })
            .disabled(!canMove)
        caption(canMove ? "More overlap gives a shape room to lean and curve. Later photos in the blend move along."
                        : "Overlap needs both photos unrotated and unlocked.")
        HStack {
            Button("Flip Shape", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { send("blendFlip", ["layer": id]) }
                .disabled(blend.tilt == 0 && blend.curve == 0 && blend.taper == 0)
            if blend.wave > 0 {
                Button("Vary Wave", systemImage: "dice") { send("blendVary", ["layer": id]) }
                    .help("Move the waves along the seam. This also varies a textured edge.")
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private func edge(_ blend: SeamBlend) -> some View {
        Picker("Edge Style", selection: setting("edgeStyle", blend.edgeStyle)) {
            ForEach(SeamEdgeStyle.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        caption(edgeDescription(blend.edgeStyle))
        if blend.edgeStyle.isTextured {
            slider("Roughness", "roughness", blend.roughness, 0...2, percent)
            slider("Texture Size", "textureScale", blend.textureScale, 0.25...4) {
                "\($0.formatted(.number.precision(.fractionLength(0...2))))×"
            }
            Button("Vary Texture", systemImage: "dice") { send("blendVary", ["layer": layer.id]) }
                .controlSize(.small)
                .help("Draw a different variation of the texture. This also moves any waves.")
        }
    }

    @ViewBuilder private func aware(_ blend: SeamBlend) -> some View {
        let current = isMatched
        Toggle("Protect People and Objects", isOn: toggle("protectSubjects", blend.protectSubjects))
        if blend.protectSubjects {
            caption(!current ? "Choose Update Match to find people and objects near this join."
                    : blend.analysis?.hasSubjects == true ? "People and objects stay whole, in the photo they belong to."
                    : "No people or objects were found near this join.")
        }
        Toggle("Adaptive Width", isOn: toggle("adaptiveWidth", blend.adaptiveWidth))
        if blend.adaptiveWidth {
            caption(current && blend.analysis?.widthProfile.isEmpty == false
                    ? "Wider through calm areas like sky and water, tighter through detail."
                    : "Choose Update Match to measure detail along this join.")
        }
        slider("Light and Shadow", "luminosity", blend.luminosity, -1...1) { value in
            abs(value) < 0.005 ? "Off" : value > 0 ? "Shadow \(percent(value))" : "Light \(percent(-value))"
        }
        caption("Toward Shadow, darker areas win near the seam, so silhouettes stand in front of the other photo's sky. Toward Light, brighter areas win.")
    }

    @ViewBuilder private func match(_ blend: SeamBlend) -> some View {
        HStack {
            Button { send("blendMatch", ["layer": layer.id]) } label: {
                if matching { Label("Matching…", systemImage: "hourglass") }
                else { Label("Update Match", systemImage: "wand.and.stars") }
            }
            Button("Remove") { send("blendWith", ["layer": layer.id, "target": ""]) }
        }
        .controlSize(.small)
        if let target {
            caption(!isMatched ? "Update Match after moving, resizing, or cropping either layer."
                    : blend.resolvedStyle == .soft && blend.isRefined ? "Match is current. Soft blending preserves each photo's colors."
                    : "Match is current. Shared detail and colors follow the seam.")
            let drawn = model.layers.filter { $0.slide == layer.slide && $0.visible && $0.opacity > 0 }
            if let above = drawn.firstIndex(where: { $0.id == layer.id }), above == 0 || drawn[above - 1].id != target.id {
                caption("Place this photo directly above its partner in Layers to use the new edge effects.")
            }
            if layer.kind == "video" || target.kind == "video" {
                caption("Video matching uses the opening frames and keeps the seam stable during playback and export.")
            }
        } else {
            caption("The blend partner was removed. Choose another layer.")
        }
        DisclosureGroup("Color and Alignment", isExpanded: $showsMatchDetails) { matchDetails(blend) }
    }

    @ViewBuilder private func matchDetails(_ blend: SeamBlend) -> some View {
        Picker("Blended side", selection: setting("edge", blend.edge)) {
            ForEach(SeamEdge.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if !blend.isRefined || blend.resolvedStyle == .seamless {
            slider("Color Match", "colorMatch", blend.colorMatch, 0...1, percent)
            Picker("Match Colors", selection: setting("colorReach", blend.colorReach)) {
                ForEach(SeamColorReach.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        Toggle("Follow Image Detail", isOn: toggle("followsDetail", blend.followsDetail))
        Toggle("Align Shared Detail", isOn: Binding(get: { blend.alignment > 0 }, set: { set("alignment", $0 ? 1.0 : 0.0) }))
        HStack(spacing: 12) {
            slider("Align X", "offsetX", blend.offsetX, -256...256, pixels)
            slider("Align Y", "offsetY", blend.offsetY, -256...256, pixels)
        }
    }

    // MARK: Helpers

    private func edgeDescription(_ style: SeamEdgeStyle) -> String {
        switch style {
        case .clean: "A smooth, even transition."
        case .organic: "Drifts like mist across the seam."
        case .brush: "Streaks across the seam like a dry brush."
        case .grain: "Dissolves the photos into each other in fine, scattered specks."
        case .glow: "Adds a soft light along the seam."
        }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
    private func pixels(_ value: Double) -> String { "\(Int(value.rounded())) px" }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func set(_ key: String, _ value: Any) {
        send("blendSet", ["layer": layer.id, "values": [key: value]])
    }

    private func setting<T: RawRepresentable>(_ key: String, _ value: T) -> Binding<T> where T.RawValue == String {
        Binding(get: { value }, set: { set(key, $0.rawValue) })
    }

    private func toggle(_ key: String, _ value: Bool) -> Binding<Bool> {
        Binding(get: { value }, set: { set(key, $0) })
    }

    private func slider(_ title: String, _ key: String, _ value: Double, _ range: ClosedRange<Double>, step: Double? = nil,
                        _ display: @escaping (Double) -> String) -> some View {
        StudioSlider(title: title, value: value, range: range, step: step, display: display, onChange: { set(key, $0) })
    }
}

/// A blend stays selected as one object while any of its joins is adjusted, matching
/// `Editor/Inspector/BlendGroupSection.swift`.
struct BlendGroupSections: View {
    /// Bottom to top, so every photo blends into the one before it.
    var members: [StudioState.LayerInfo]
    var send: (String, [String: Any]) -> Void

    @State private var joinID = ""

    private var model: StudioModel { .shared }
    private var joins: [StudioState.LayerInfo] { Array(members.dropFirst()) }
    private var activeJoin: StudioState.LayerInfo? { joins.first { $0.id == joinID } ?? joins.first }
    private var matching: Bool { !model.state.matching.isEmpty }
    private var blends: [SeamBlend] { members.compactMap { $0.imageProperties.seamBlend } }

    /// What every join has in common, or empty when they differ.
    private func shared(_ value: (SeamBlend) -> String) -> String {
        let values = Set(blends.map(value))
        return values.count == 1 ? values.first! : ""
    }

    private func look(_ title: String, _ key: String, _ value: String, mixed: String = "Mixed",
                      _ options: [(id: String, title: String)]) -> some View {
        Picker(title, selection: Binding(get: { value }, set: { next in
            let ids = members.map(\.id)
            if next.isEmpty { return }
            if key == "shape" { send("blendShape", ["layers": ids, "value": next]) }
            else { send("blendSet", ["layers": ids, "values": [key: next]]) }
        })) {
            Text(mixed).tag("")
            ForEach(options, id: \.id) { Text($0.title).tag($0.id) }
        }
    }

    var body: some View {
        let locked = members.contains(where: \.locked)
        Section("Blended Photos") {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(members.enumerated()), id: \.element.id) { index, layer in
                        Button { send("enterGroup", ["layer": layer.id]) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                MediaThumbView(path: layer.path, video: layer.kind == "video", at: StudioModel.shared.clipStart(for: layer))
                                    .frame(width: 82, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                Text("\(index + 1). \(layer.name)").font(.caption).lineLimit(1)
                            }
                            .frame(width: 82)
                        }
                        .buttonStyle(.plain)
                        .help("Edit \(layer.name)")
                        .accessibilityLabel("Edit photo \(index + 1): \(layer.name)")
                    }
                }
                .padding(.vertical, 3)
            }
            Text("Move or resize the whole blend. Select a photo above to crop or replace it; Escape returns to the group.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Menu("Add Photo", systemImage: "photo.badge.plus") { addMenu }
                Button("Separate Photos") { send("separateBlend", [:]) }
                    .help("Remove blending and ungroup the photos")
            }
            .controlSize(.small)
            .disabled(matching || locked)
        }
        Section("Group Look") {
            look("All Join Styles", "style", shared(\.style.rawValue), SeamStyle.allCases.map { ($0.rawValue, $0.title) })
            look("All Edge Styles", "edgeStyle", shared(\.edgeStyle.rawValue), SeamEdgeStyle.allCases.map { ($0.rawValue, $0.title) })
            look("All Shapes", "shape", shared { blend in SeamShapePreset.allCases.first { $0.matches(blend) }?.rawValue ?? "" },
                 mixed: "Custom", SeamShapePreset.allCases.map { ($0.rawValue, $0.title) })
            Button(matching ? "Matching All Joins…" : "Update All Matches", systemImage: "wand.and.stars") {
                send("blendMatch", ["layers": members.map(\.id)])
            }
            .controlSize(.small)
        }
        .disabled(matching || locked)
        Section("Choose a Join") {
            Picker("Photo Pair", selection: Binding(get: { activeJoin?.id ?? "" }, set: { joinID = $0 })) {
                ForEach(Array(joins.enumerated()), id: \.element.id) { index, photo in
                    let blend = photo.imageProperties.seamBlend
                    let target = blend.flatMap { blend in model.layers.first { $0.id == blend.targetLayerID } } ?? members[index]
                    Text("\(target.name) ↔ \(photo.name)").tag(photo.id)
                }
            }
            if let photo = activeJoin, photo.imageProperties.seamBlend == nil,
               let index = members.firstIndex(where: { $0.id == photo.id }), index > 0 {
                Button("Blend This Join", systemImage: "square.on.square") {
                    send("blendWith", ["layer": photo.id, "target": members[index - 1].id])
                }
                .disabled(matching || photo.locked)
            }
        }
        if let photo = activeJoin, photo.imageProperties.seamBlend != nil {
            SeamBlendSections(layer: photo, isGroupJoin: true, send: send).id(photo.id)
        }
    }

    @ViewBuilder private var addMenu: some View {
        let ids = Set(members.map(\.id))
        let others = model.layers.filter {
            $0.slide == members.first?.slide && !ids.contains($0.id) && $0.imageProperties.assetID != nil && !$0.locked && $0.visible
        }
        Section("From Media") {
            ForEach(model.sortedMedia()) { item in Button(item.name) { send("blendAdd", ["asset": item.id]) } }
        }
        if !others.isEmpty {
            Section("On This Slide") {
                ForEach(others) { photo in Button(photo.name) { send("blendAdd", ["layer": photo.id]) } }
            }
        }
        Divider()
        Button("Import Photos…") { importToLibrary() }
    }

    private func importToLibrary() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie]
        panel.prompt = "Import"
        panel.begin { response in
            if response == .OK { send("importLibrary", ["paths": panel.urls.map(\.path)]) }
        }
    }
}

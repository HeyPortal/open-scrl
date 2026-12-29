import SwiftUI

struct SeamBlendSection: View {
    var controller: EditorController
    var layer: Layer
    var isGroupJoin = false
    @State private var showsMatchDetails = false

    var body: some View {
        let id = layer.id
        let blend = layer.image?.seamBlend
        let target = blend.flatMap { controller.project.layer($0.targetLayerID) }
        let matching = controller.analyzingSeamLayerID == id || controller.analyzingSeamLayerIDs.contains(id)
        Group {
            Section("Seam Blend") {
                if layer.image?.assetID != nil {
                    partner(blend: blend, target: target)
                    if let blend {
                        look(blend)
                    } else {
                        empty
                    }
                }
            }
            if layer.image?.assetID != nil, let blend {
                Section("Seam Shape") { shape(blend) }
                Section("Seam Edge") { edge(blend) }
                Section("Photo Aware") { aware(blend, target: target) }
                Section("Match") { match(blend, target: target, matching: matching) }
            }
        }
        .disabled(layer.locked || matching)
    }

    // MARK: Sections

    @ViewBuilder private func partner(blend: SeamBlend?, target: Layer?) -> some View {
        let id = layer.id
        if isGroupJoin {
            LabeledContent("Blends with", value: target?.name ?? "No join")
        } else {
            let candidates = controller.seamCandidates(for: id)
            Picker("Blend with", selection: Binding(get: { blend?.targetLayerID ?? "" }, set: { targetID in
                if targetID.isEmpty { controller.removeSeamBlend(id) }
                else { controller.startSeamBlend(id, with: targetID) }
            })) {
                Text("None").tag("")
                ForEach(candidates) { candidate in Text(candidate.name).tag(candidate.id) }
                if let target, !candidates.contains(where: { $0.id == target.id }) { Text(target.name).tag(target.id) }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if controller.seamCandidates(for: layer.id).isEmpty {
            Text("Add a second photo or video to this slide to blend their seam.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Button("Blend with Nearest Layer", systemImage: "square.on.square") { controller.blendSelectedSeam() }
                .controlSize(.small)
            Text("Blend only the join between two layers. Touching layers get a small overlap automatically.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func look(_ blend: SeamBlend) -> some View {
        Picker("Blend Style", selection: setting(\.style, fallback: .automatic)) {
            ForEach(blend.isExposure ? [.doubleExposure] + SeamStyle.seams : SeamStyle.seams, id: \.self) { style in Text(style.title).tag(style) }
        }
        if !blend.isRefined {
            caption("This blend keeps its original look until you edit it.")
        } else {
            caption(blend.style == .automatic ? "Automatic: \(blend.resolvedStyle.title). Choose a style to override the match." :
                    blend.style == .seamless ? "Aligns shared detail and matches colors for a continuous scene." :
                    "Mixes different scenes with a soft, layered transition.")
        }
        slider("Width", value: binding(\.width, fallback: 80),
               range: 1...max(2, min(1024, blend.edge.isHorizontal ? layer.width : layer.height)),
               display: "\(Int(blend.width.rounded())) px")
        slider("Position", value: binding(\.position, fallback: 0.5), range: 0...1, display: percent(blend.position))
    }

    @ViewBuilder private func shape(_ blend: SeamBlend) -> some View {
        let id = layer.id
        let current = SeamShapePreset.allCases.first { $0.matches(blend) }
        HStack(spacing: 4) {
            ForEach(SeamShapePreset.allCases) { preset in
                Button { controller.applySeamShape(id, preset) } label: {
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
        slider("Tilt", value: binding(\.tilt, fallback: 0), range: -1...1, display: percent(blend.tilt))
        slider("Curve", value: binding(\.curve, fallback: 0), range: -1...1, display: percent(blend.curve))
        slider("Wave", value: binding(\.wave, fallback: 0), range: 0...1, display: percent(blend.wave))
        if blend.wave > 0 {
            slider("Waves", value: binding(\.waveCount, fallback: 2), range: 0.5...8, step: 0.5,
                   display: blend.waveCount.formatted(.number.precision(.fractionLength(0...1))))
        }
        slider("Taper", value: binding(\.taper, fallback: 0), range: -0.9...0.9, display: percent(blend.taper))
        let canMove = controller.canAdjustSeamOverlap(id)
        slider("Overlap", value: Binding(get: { clamp(controller.seamOverlap(id), 0.05, 0.8) }, set: { controller.setSeamOverlap(id, to: $0) }),
               range: 0.05...0.8, display: percent(controller.seamOverlap(id)), undoName: "Adjust Blend Overlap",
               onEnd: { controller.finishSeamOverlap(id) })
            .disabled(!canMove)
        caption(canMove ? "More overlap gives a shape room to lean and curve. Later photos in the blend move along."
                        : "Overlap needs both photos unrotated and unlocked.")
        HStack {
            Button("Flip Shape", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { controller.flipSeamShape(id) }
                .disabled(blend.tilt == 0 && blend.curve == 0 && blend.taper == 0)
            if blend.wave > 0 {
                Button("Vary Wave", systemImage: "dice") { controller.varySeamTexture(id) }
                    .help("Move the waves along the seam. This also varies a textured edge.")
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private func edge(_ blend: SeamBlend) -> some View {
        let id = layer.id
        Picker("Edge Style", selection: setting(\.edgeStyle, fallback: .clean)) {
            ForEach(SeamEdgeStyle.allCases, id: \.self) { style in Text(style.title).tag(style) }
        }
        caption(edgeDescription(blend.edgeStyle))
        if blend.edgeStyle.isTextured {
            slider("Roughness", value: binding(\.roughness, fallback: 1), range: 0...2, display: percent(blend.roughness))
            slider("Texture Size", value: binding(\.textureScale, fallback: 1), range: 0.25...4,
                   display: "\(blend.textureScale.formatted(.number.precision(.fractionLength(0...2))))×")
            Button("Vary Texture", systemImage: "dice") { controller.varySeamTexture(id) }
                .controlSize(.small)
                .help("Draw a different variation of the texture. This also moves any waves.")
        }
    }

    @ViewBuilder private func aware(_ blend: SeamBlend, target: Layer?) -> some View {
        let current = target.flatMap { target in blend.analysis.map { $0.matches(layer, target, edge: blend.edge) } } == true
        Toggle("Protect People and Objects", isOn: setting(\.protectSubjects, fallback: false, name: "Change Subject Protection"))
        if blend.protectSubjects {
            caption(!current ? "Choose Update Match to find people and objects near this join."
                    : blend.analysis?.hasSubjects == true ? "People and objects stay whole, in the photo they belong to."
                    : "No people or objects were found near this join.")
        }
        Toggle("Adaptive Width", isOn: setting(\.adaptiveWidth, fallback: false, name: "Change Adaptive Width"))
        if blend.adaptiveWidth {
            caption(current && blend.analysis?.widthProfile.isEmpty == false
                    ? "Wider through calm areas like sky and water, tighter through detail."
                    : "Choose Update Match to measure detail along this join.")
        }
        slider("Light and Shadow", value: binding(\.luminosity, fallback: 0), range: -1...1, display: lightDescription(blend.luminosity))
        caption("Toward Shadow, darker areas win near the seam, so silhouettes stand in front of the other photo's sky. Toward Light, brighter areas win.")
    }

    @ViewBuilder private func match(_ blend: SeamBlend, target: Layer?, matching: Bool) -> some View {
        let id = layer.id
        HStack {
            Button { controller.updateSeamMatch(id) } label: {
                if matching { Label("Matching…", systemImage: "hourglass") }
                else { Label("Update Match", systemImage: "wand.and.stars") }
            }
            Button("Remove") { controller.removeSeamBlend(id) }
        }
        .controlSize(.small)
        if let target {
            let current = blend.analysis?.matches(layer, target, edge: blend.edge) == true
            caption(current ? (blend.resolvedStyle == .soft && blend.isRefined ? "Match is current. Soft blending preserves each photo's colors." : "Match is current. Shared detail and colors follow the seam.")
                    : "Update Match after moving, resizing, or cropping either layer.")
            if let location = controller.project.locate(layer: id) {
                let drawn = controller.project.slides[location.slide].layers.filter { $0.visible && $0.opacity > 0 }
                if let foreground = drawn.firstIndex(where: { $0.id == id }), foreground == 0 || drawn[foreground - 1].id != target.id {
                    caption("Place this photo directly above its partner in Layers to use the new edge effects.")
                }
            }
            if controller.project.asset(layer.image?.assetID)?.mediaKind.isAnimated == true || controller.project.asset(target.image?.assetID)?.mediaKind.isAnimated == true {
                caption("Video matching uses the opening frames and keeps the seam stable during playback and export.")
            }
        } else {
            caption("The blend partner was removed. Choose another layer.")
        }
        DisclosureGroup("Color and Alignment", isExpanded: $showsMatchDetails) {
            matchDetails(blend)
        }
    }

    @ViewBuilder private func matchDetails(_ blend: SeamBlend) -> some View {
        let id = layer.id
        Picker("Blended side", selection: controller.layerBinding(id, name: "Change Seam Side", fallback: SeamEdge.left,
            get: { $0.image?.seamBlend?.edge }, set: { $0.image?.seamBlend?.edge = $1; $0.image?.seamBlend?.analysis = nil })) {
            ForEach(SeamEdge.allCases, id: \.self) { edge in Text(edge.title).tag(edge) }
        }
        if !blend.isRefined || blend.resolvedStyle == .seamless {
            slider("Color Match", value: binding(\.colorMatch, fallback: 1), range: 0...1, display: percent(blend.colorMatch))
            Picker("Match Colors", selection: setting(\.colorReach, fallback: .nearSeam)) {
                ForEach(SeamColorReach.allCases, id: \.self) { reach in Text(reach.title).tag(reach) }
            }
        }
        Toggle("Follow Image Detail", isOn: controller.layerBinding(id, name: "Change Seam Path", fallback: true,
            get: { $0.image?.seamBlend?.followsDetail }, set: { $0.image?.seamBlend?.followsDetail = $1 }))
        Toggle("Align Shared Detail", isOn: Binding(get: { blend.alignment > 0 }, set: { enabled in
            controller.updateLayer(id, "Change Seam Alignment") { $0.image?.seamBlend?.alignment = enabled ? 1 : 0 }
        }))
        HStack(spacing: 12) {
            slider("Align X", value: binding(\.offsetX, fallback: 0), range: -256...256, display: "\(Int(blend.offsetX.rounded())) px")
            slider("Align Y", value: binding(\.offsetY, fallback: 0), range: -256...256, display: "\(Int(blend.offsetY.rounded())) px")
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
        case .leak: "Lets warm light in along the seam, like film that was opened early."
        }
    }

    private func lightDescription(_ value: Double) -> String {
        if abs(value) < 0.005 { return "Off" }
        return value > 0 ? "Shadow \(percent(value))" : "Light \(percent(-value))"
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func setting<T>(_ keyPath: WritableKeyPath<SeamBlend, T>, fallback: T, name: String = "Change Seam Style") -> Binding<T> {
        controller.layerBinding(layer.id, name: name, fallback: fallback,
                                get: { $0.image?.seamBlend?[keyPath: keyPath] }, set: { $0.image?.seamBlend?[keyPath: keyPath] = $1 })
    }

    private func binding(_ keyPath: WritableKeyPath<SeamBlend, Double>, fallback: Double) -> Binding<Double> {
        controller.layerBinding(layer.id, name: "Adjust Seam Blend", fallback: fallback,
                                get: { $0.image?.seamBlend?[keyPath: keyPath] }, set: { $0.image?.seamBlend?[keyPath: keyPath] = $1 })
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double? = nil, display: String,
                        undoName: String = "Adjust Seam Blend", onEnd: (() -> Void)? = nil) -> some View {
        GestureSlider(title: title, value: value, range: range, step: step, display: display, controller: controller,
                      undoName: undoName, onEnd: onEnd)
    }
}

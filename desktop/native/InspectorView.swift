import SwiftUI

struct StudioInspector: View {
    @Bindable var model: StudioModel

    var body: some View {
        let active = model.state.active
        let activeLayers = model.activeLayers
        let layerCount = activeLayers.count

        VStack(spacing: 0) {
            Picker("Inspector", selection: $model.inspectorTab) {
                Text("Design").tag(StudioModel.InspectorTab.design)
                Text(layerCount > 0 ? "Layers (\(layerCount))" : "Layers").tag(StudioModel.InspectorTab.layers)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 4)

            switch model.inspectorTab {
            case .design:
                let selectedLayers = model.selectedLayers
                if selectedLayers.count > 1 {
                    let slide = selectedLayers.first?.slide ?? active
                    let slideLayers = model.layers.filter { $0.slide == slide }
                    MultiSelectionInspectorView(
                        layers: selectedLayers,
                        slideLayers: slideLayers,
                        send: { cmd, args in model.send(cmd, args) }
                    )
                } else if let layer = model.selectedLayer {
                    let slideLayers = model.layers.filter { $0.slide == layer.slide }
                    let slideIndex = slideLayers.firstIndex { $0.id == layer.id } ?? 0
                    LayerInspectorView(
                        layer: layer,
                        slideLayerIndex: slideIndex,
                        slideLayerCount: max(1, slideLayers.count),
                        send: { cmd, args in model.send(cmd, args) },
                        setField: { id, field, value in model.set(id, field, value) },
                        setStyle: { id, values in model.style(id, values) }
                    )
                    .id(layer.id)
                } else {
                    let state = model.state
                    let activeSlide = model.activeSlide
                    SlideInspectorView(
                        model: model,
                        slide: activeSlide,
                        active: active,
                        slideCount: model.slides.count,
                        layerCount: activeSlide?.layers ?? layerCount,
                        format: state.format,
                        width: state.width,
                        height: state.height,
                        send: { cmd, args in model.send(cmd, args) }
                    )
                }
            case .layers:
                LayersListView(
                    layers: activeLayers,
                    selection: Set(model.state.selection),
                    send: { cmd, args in model.send(cmd, args) }
                )
            }
        }
    }
}

struct LayerInspectorView: View {
    var layer: StudioState.LayerInfo
    var slideLayerIndex: Int
    var slideLayerCount: Int
    var send: (String, [String: Any]) -> Void
    var setField: (String, String, Double) -> Void
    var setStyle: (String, [String: Any]) -> Void

    @State private var nameDraft = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        // Does not read StudioLiveGeometry; only the fixed-size leaf views in the header and
        // Position & Size section observe it.
        Form {
            Section { header }

            switch layer.kind {
            case "image", "video":
                PhotoInspectorSections(layer: layer, send: send, setField: setField, setStyle: setStyle)
            case "text":
                TextInspectorSections(layer: layer, setStyle: setStyle)
            default:
                ShapeInspectorSection(layer: layer, setStyle: setStyle)
            }

            ShadowInspectorSection(layer: layer, setStyle: setStyle)
            PositionInspectorSection(layer: layer, setField: setField)
            ArrangeInspectorSection(
                layer: layer,
                index: slideLayerIndex,
                count: slideLayerCount,
                send: send
            )
        }
        .formStyle(.grouped)
        .onAppear {
            nameDraft = layer.name
            renameIfAsked()
        }
        .onChange(of: StudioModel.shared.renameRequest) { renameIfAsked() }
        .onChange(of: layer.name) { _, next in
            if !nameFocused { nameDraft = next }
        }
    }

    private func renameIfAsked() {
        guard StudioModel.shared.renameRequest == layer.id else { return }
        StudioModel.shared.renameRequest = nil
        DispatchQueue.main.async { nameFocused = true }
    }

    private var header: some View {
        let id = layer.id
        return HStack(spacing: 10) {
            Image(systemName: layerKindSymbol(layer.kind, shapeKind: layer.shapeKind, emptyPhoto: layer.isEmptyImageSlot))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.tint.opacity(0.15)))

            VStack(alignment: .leading, spacing: 1) {
                TextField("Layer Name", text: $nameDraft)
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .font(.headline)
                    .focused($nameFocused)
                    .onSubmit {
                        commitName()
                        nameFocused = false
                    }
                    .onExitCommand {
                        nameDraft = layer.name
                        nameFocused = false
                    }
                    .onChange(of: nameFocused) { _, focused in
                        if focused {
                            nameDraft = layer.name
                        } else {
                            commitName()
                            DispatchQueue.main.async {
                                if !StudioModel.shared.isEditingText { StudioModel.shared.focusEditor() }
                            }
                        }
                    }

                LiveDimensionsCaption(
                    live: StudioLiveGeometry.shared,
                    locked: layer.locked,
                    visible: layer.visible
                )
                if layer.style?.groupID != nil {
                    Button(layer.style?.groupKind == .blend ? "In a Blend Group" : "In a Group") {
                        send("selectParent", [:])
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("Select the whole group (Esc)")
                }
            }

            Spacer(minLength: 4)

            Button { send("lock", ["layer": id]) } label: {
                Image(systemName: layer.locked ? "lock.fill" : "lock.open")
                    .foregroundStyle(layer.locked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.borderless)
            .help(layer.locked ? "Unlock layer (⇧⌘L)" : "Lock layer (⇧⌘L)")
            .accessibilityLabel(layer.locked ? "Unlock layer" : "Lock layer")

            Button { send("hide", ["layer": id]) } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash")
                    .foregroundStyle(layer.visible ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            }
            .buttonStyle(.borderless)
            .help(layer.visible ? "Hide layer (⇧⌘H)" : "Show layer (⇧⌘H)")
            .accessibilityLabel(layer.visible ? "Hide layer" : "Show layer")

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
            .accessibilityLabel("More layer actions")
        }
    }

    private func commitName() {
        let next = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if next.isEmpty {
            nameDraft = layer.name
            return
        }
        if next != layer.name {
            send("rename", ["layer": layer.id, "value": next])
        }
    }
}

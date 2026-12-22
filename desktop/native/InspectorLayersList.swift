import SwiftUI

/// The active slide's layers, front-most first. Groups get a collapsible header row;
/// ⌘- and ⇧-click select several; dragging a layer between a group's members adds it to the
/// group, and dragging it out takes it out. Matches `Editor/Inspector/LayersList.swift`.
struct LayersListView: View {
    @Environment(StudioModel.self) private var model
    var layers: [StudioState.LayerInfo]
    var selection: Set<String>
    var send: (String, [String: Any]) -> Void

    @State private var renamingID: String?
    @State private var collapsed: Set<String> = []

    enum Row: Identifiable {
        case group(tag: String, groupID: String, members: [StudioState.LayerInfo])
        case layer(StudioState.LayerInfo, groupID: String?)

        var id: String {
            switch self {
            case .group(let tag, _, _): tag
            case .layer(let layer, _): layer.id
            }
        }
    }

    static func rows(_ topFirst: [StudioState.LayerInfo], collapsed: Set<String>) -> [Row] {
        var rows: [Row] = []
        var i = 0
        while i < topFirst.count {
            let group = topFirst[i].style?.groupID
            var j = i + 1
            while let group, j < topFirst.count, topFirst[j].style?.groupID == group { j += 1 }
            guard let group, j - i >= 2 else {
                rows.append(.layer(topFirst[i], groupID: nil))
                i += 1
                continue
            }
            let members = Array(topFirst[i..<j])
            rows.append(.group(tag: "group:\(group):\(i)", groupID: group, members: members))
            if !collapsed.contains(group) { rows += members.map { .layer($0, groupID: group) } }
            i = j
        }
        return rows
    }

    var body: some View {
        let rows = Self.rows(layers, collapsed: collapsed)
        if layers.isEmpty {
            ContentUnavailableView {
                Label("Empty Slide", systemImage: "square.3.layers.3d")
            } description: {
                Text("Add photos, text, or shapes from the sidebar or toolbar.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: selectionBinding(rows)) {
                Section {
                    ForEach(rows) { row in
                        switch row {
                        case .group(let tag, let group, let members):
                            GroupRowView(
                                members: members,
                                collapsed: collapsed.contains(group),
                                toggle: { toggle(group) },
                                onToggleLock: { send("lock", ["layers": members.map(\.id)]) },
                                onToggleVisible: { send("hide", ["layers": members.map(\.id)]) }
                            )
                            .tag(tag)
                            .moveDisabled(true)
                        case .layer(let layer, let group):
                            LayerRowView(
                                layer: layer,
                                renamingID: $renamingID,
                                onRename: { next in send("rename", ["layer": layer.id, "value": next]) },
                                onToggleLock: { send("lock", ["layer": layer.id]) },
                                onToggleVisible: { send("hide", ["layer": layer.id]) }
                            )
                            .padding(.leading, group == nil ? 0 : 18)
                            .tag(layer.id)
                        }
                    }
                    .onMove { source, destination in
                        move(rows, from: source, to: destination)
                    }
                } header: {
                    Text("Front to back · drag to reorder")
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self) { ids in
                rowMenu(for: ids, rows: rows)
            } primaryAction: { ids in
                guard ids.count == 1, let id = ids.first else { return }
                if case .group(_, let group, _)? = rows.first(where: { $0.id == id }) {
                    toggle(group)
                } else {
                    renamingID = id
                }
            }
            .onDeleteCommand {
                if !selection.isEmpty { send("delete", [:]) }
            }
        }
    }

    private func toggle(_ group: String) {
        if collapsed.contains(group) { collapsed.remove(group) } else { collapsed.insert(group) }
    }

    /// A group's header counts as selected when all its members are selected.
    private func selectionBinding(_ rows: [Row]) -> Binding<Set<String>> {
        var groups: [String: [String]] = [:]
        for case .group(let tag, _, let members) in rows { groups[tag] = members.map(\.id) }
        var current = selection
        for (tag, ids) in groups where ids.allSatisfy(current.contains) { current.insert(tag) }
        let shown = current
        return Binding(
            get: { shown },
            set: { next in
                var ids = Set(next.filter { groups[$0] == nil })
                for (tag, members) in groups {
                    let had = shown.contains(tag), has = next.contains(tag)
                    if has && (!had || !members.contains(where: next.contains)) { ids.formUnion(members) }
                    if had && !has && members.allSatisfy(next.contains) { ids.subtract(members) }
                }
                guard ids != selection else { return }
                let order = layers.reversed().map(\.id).filter(ids.contains)
                if order.isEmpty {
                    send("select", ["layers": []])
                } else {
                    let clicked = next.subtracting(shown).first.map { groups[$0]?.first ?? $0 } ?? order.last ?? ""
                    send("select", ["layers": order, "primary": clicked])
                }
            }
        )
    }

    private func move(_ rows: [Row], from source: IndexSet, to destination: Int) {
        guard source.count == 1, let from = source.first, case .layer(let layer, let oldGroup) = rows[from] else { return }
        var moved = rows
        moved.move(fromOffsets: source, toOffset: destination)
        guard let at = moved.firstIndex(where: { $0.id == layer.id }) else { return }
        let above = at > 0 ? moved[at - 1] : nil
        let below = at + 1 < moved.count ? moved[at + 1] : nil
        var groupAbove: String?
        var aboveIsHeader = false
        switch above {
        case .group(_, let group, _)?:
            groupAbove = collapsed.contains(group) ? nil : group
            aboveIsHeader = groupAbove != nil
        case .layer(_, let group)?:
            groupAbove = group
        case nil:
            break
        }
        var groupBelow: String?
        if case .layer(_, let group)? = below { groupBelow = group }
        var next: String?
        if let groupAbove, groupAbove == groupBelow || aboveIsHeader { next = groupAbove }
        else if let oldGroup, groupAbove == oldGroup || groupBelow == oldGroup { next = oldGroup }

        let topFirst = moved.flatMap { row -> [String] in
            switch row {
            case .group(_, let group, let members): collapsed.contains(group) ? members.map(\.id) : []
            case .layer(let l, _): [l.id]
            }
        }
        var args: [String: Any] = ["order": Array(topFirst.reversed())]
        if next != oldGroup {
            args["regroup"] = ["id": layer.id, "groupId": next as Any]
        }
        send("reorderLayers", args)
    }

    @ViewBuilder private func rowMenu(for ids: Set<String>, rows: [Row]) -> some View {
        let isGroupRow = ids.count == 1 && ids.first?.hasPrefix("group:") == true
        let multi = ids.count > 1 || isGroupRow || (ids.count == 1 && selection.count > 1 && ids.isSubset(of: selection))
        if multi {
            let groupMembers: [StudioState.LayerInfo]? = if isGroupRow,
                case .group(_, _, let members)? = rows.first(where: { $0.id == ids.first }) {
                members
            } else {
                nil
            }
            let targetIDs: Set<String> = if let groupMembers {
                Set(groupMembers.map(\.id))
            } else {
                ids.count > 1 ? ids : selection
            }
            let targetLayers = layers.filter { targetIDs.contains($0.id) }
            let allLocked = !targetLayers.isEmpty && targetLayers.allSatisfy(\.locked)
            let allVisible = !targetLayers.isEmpty && targetLayers.allSatisfy(\.visible)
            let list = layers.reversed().map(\.id).filter(targetIDs.contains)
            let canUngroup = targetLayers.contains { $0.style?.groupID != nil }
            let distinctGroups = Set(targetLayers.compactMap { $0.style?.groupID })
            let isOneGroup = distinctGroups.count == 1 && targetLayers.allSatisfy { $0.style?.groupID != nil }
            let canGroup = targetLayers.count >= 2 && !isOneGroup

            if let groupMembers, !groupMembers.allSatisfy({ selection.contains($0.id) }) {
                Button("Select Group") {
                    send("select", ["layers": groupMembers.reversed().map(\.id)])
                }
            }
            Button("Group", systemImage: "square.on.square.dashed") {
                if targetIDs != selection { send("select", ["layers": list]) }
                send("group", [:])
            }
            .disabled(!canGroup)
            Button("Ungroup", systemImage: "square.on.square.squareshape.controlhandles") {
                if targetIDs != selection { send("select", ["layers": list]) }
                send("ungroup", [:])
            }
            .disabled(!canUngroup)
            Divider()
            Button("Duplicate", systemImage: "plus.square.on.square") {
                if targetIDs != selection { send("select", ["layers": list]) }
                send("duplicate", [:])
            }
            Button(allLocked ? "Unlock All" : "Lock All", systemImage: allLocked ? "lock.open" : "lock") {
                send("lock", ["layers": list])
            }
            Button(allVisible ? "Hide All" : "Show All", systemImage: allVisible ? "eye.slash" : "eye") {
                send("hide", ["layers": list])
            }
            Divider()
            Button("Bring to Front", systemImage: "square.3.layers.3d.top.filled") {
                send("order", ["layers": list, "value": "front"])
            }
            Button("Send to Back", systemImage: "square.3.layers.3d.bottom.filled") {
                send("order", ["layers": list, "value": "back"])
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) {
                if targetIDs != selection { send("select", ["layers": list]) }
                send("delete", [:])
            }
        } else if let id = ids.first,
                  let index = layers.firstIndex(where: { $0.id == id }) {
            let layer = layers[index]
            let canFront = index > 0
            let canBack = index + 1 < layers.count

            Button("Rename", systemImage: "pencil") { renamingID = id }
            if model.canTrim(layer) {
                Button("Trim Video…", systemImage: "scissors") { send("beginTrim", ["layer": id]) }
            }
            Button("Duplicate", systemImage: "plus.square.on.square") {
                if selection != [id] { send("select", ["layer": id]) }
                send("duplicate", [:])
            }
            Button(layer.locked ? "Unlock" : "Lock", systemImage: layer.locked ? "lock.open" : "lock") {
                send("lock", ["layer": id])
            }
            Button(layer.visible ? "Hide" : "Show", systemImage: layer.visible ? "eye.slash" : "eye") {
                send("hide", ["layer": id])
            }
            if layer.style?.groupID != nil {
                Button("Take Out of Group") {
                    send("ungroupMember", ["layer": id])
                }
            }
            Divider()
            Button("Bring to Front", systemImage: "square.3.layers.3d.top.filled") {
                send("order", ["layer": id, "value": "front"])
            }
            .disabled(!canFront)
            Button("Bring Forward", systemImage: "square.2.layers.3d.top.filled") {
                send("order", ["layer": id, "value": "forward"])
            }
            .disabled(!canFront)
            Button("Send Backward", systemImage: "square.2.layers.3d.bottom.filled") {
                send("order", ["layer": id, "value": "backward"])
            }
            .disabled(!canBack)
            Button("Send to Back", systemImage: "square.3.layers.3d.bottom.filled") {
                send("order", ["layer": id, "value": "back"])
            }
            .disabled(!canBack)
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) {
                if selection != [id] { send("select", ["layer": id]) }
                send("delete", [:])
            }
        }
    }
}

private struct GroupRowView: View {
    var members: [StudioState.LayerInfo]
    var collapsed: Bool
    var toggle: () -> Void
    var onToggleLock: () -> Void
    var onToggleVisible: () -> Void

    @State private var hovering = false

    var body: some View {
        let locked = members.allSatisfy(\.locked)
        let visible = members.contains(where: \.visible)
        let blended = members.allSatisfy { $0.style?.groupKind == .blend }
        HStack(spacing: 6) {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: 12)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(collapsed ? "Show layers" : "Hide layers")

            Image(systemName: blended ? "photo.stack" : "square.on.square.dashed")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.quaternary.opacity(0.7)))

            Text(blended ? "Blend Group" : "Group")
                .lineLimit(1)
                .strikethrough(!visible)
                .foregroundStyle(visible ? .primary : .secondary)

            Text("\(members.count)")
                .monospacedDigit()
                .foregroundStyle(.tertiary)

            Spacer(minLength: 4)

            if locked || hovering {
                Button(action: onToggleLock) {
                    Image(systemName: locked ? "lock.fill" : "lock.open")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(locked ? .primary : .secondary)
                .help(locked ? "Unlock group" : "Lock group")
            }
            Button(action: onToggleVisible) {
                Image(systemName: visible ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(visible ? .secondary : .primary)
            .opacity(visible && !hovering ? 0.5 : 1)
            .help(visible ? "Hide group" : "Show group")
        }
        .padding(.vertical, 2)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(blended ? "Blend Group" : "Group") of \(members.count)\(collapsed ? ", collapsed" : "")")
    }
}

private struct LayerRowView: View {
    @Environment(StudioModel.self) private var model
    var layer: StudioState.LayerInfo
    @Binding var renamingID: String?
    var onRename: (String) -> Void
    var onToggleLock: () -> Void
    var onToggleVisible: () -> Void

    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            thumbnail
            if renamingID == layer.id {
                TextField("Name", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onAppear {
                        draft = layer.name
                        focused = true
                    }
                    .onSubmit { commit() }
                    .onExitCommand { cancel() }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused {
                            commit()
                            DispatchQueue.main.async {
                                if !model.isEditingText { model.focusEditor() }
                            }
                        }
                    }
            } else {
                Text(layer.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(!layer.visible)
                    .foregroundStyle(layer.visible ? .primary : .secondary)
            }
            Spacer(minLength: 4)
            if layer.locked || hovering {
                Button(action: onToggleLock) {
                    Image(systemName: layer.locked ? "lock.fill" : "lock.open")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(layer.locked ? .primary : .secondary)
                .help(layer.locked ? "Unlock" : "Lock")
                .accessibilityLabel(layer.locked ? "Unlock \(layer.name)" : "Lock \(layer.name)")
            }
            Button(action: onToggleVisible) {
                Image(systemName: layer.visible ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(layer.visible ? .secondary : .primary)
            .opacity(layer.visible && !hovering ? 0.5 : 1)
            .help(layer.visible ? "Hide" : "Show")
            .accessibilityLabel(layer.visible ? "Hide \(layer.name)" : "Show \(layer.name)")
        }
        .padding(.vertical, 2)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(layer.name)\(layer.locked ? ", locked" : "")\(layer.visible ? "" : ", hidden")")
    }

    @ViewBuilder private var thumbnail: some View {
        Group {
            if layer.isMedia, !layer.isEmptyImageSlot {
                MediaThumbView(path: layer.path, video: layer.kind == "video",
                               photo: layer.path.isEmpty ? model.media.first { $0.id == layer.style?.image?.assetID }?.photo : nil,
                               at: model.clipStart(for: layer))
            } else {
                Image(systemName: rowSymbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 24, height: 24)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.quaternary.opacity(0.7)))
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var rowSymbol: String {
        switch layer.kind {
        case "image": "photo"
        case "video": "video"
        case "text": "textformat"
        case "shape": layer.shapeKind == .ellipse ? "circle.fill" : "square.fill"
        default: "square.on.square"
        }
    }

    private func commit() {
        guard renamingID == layer.id else { return }
        renamingID = nil
        let next = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !next.isEmpty, next != layer.name { onRename(next) }
    }

    private func cancel() {
        guard renamingID == layer.id else { return }
        renamingID = nil
        draft = layer.name
    }
}

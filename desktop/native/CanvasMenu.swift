import AppKit

/// The canvas's right-click menus, after the original's `EditorMenus.swift`.
@MainActor
private struct CanvasMenu {
    var model: StudioModel

    private final class Item: NSMenuItem {
        private let handler: () -> Void
        init(_ title: String, _ symbol: String?, _ enabled: Bool, _ handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
            isEnabled = enabled
            if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        }
        required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        @objc private func run() { handler() }
    }

    private func item(_ title: String, _ symbol: String? = nil, enabled: Bool = true,
                             _ command: String, _ values: [String: Any] = [:]) -> NSMenuItem {
        Item(title, symbol, enabled) { [model] in model.send(command, values) }
    }

    private func menu(_ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        return menu
    }

    private func submenu(_ title: String, _ symbol: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.submenu = menu(items)
        return item
    }

    private func align(toSlide: Bool, enabled: Bool) -> NSMenuItem {
        func edge(_ title: String, _ symbol: String, _ value: String) -> NSMenuItem {
            item(title, symbol, enabled: enabled, "align", ["value": value, "toSlide": toSlide])
        }
        return submenu(toSlide ? "Align to Slide" : "Align", "align.horizontal.center", [
            edge("Left", "align.horizontal.left", "left"), edge("Center", "align.horizontal.center", "center"), edge("Right", "align.horizontal.right", "right"),
            .separator(),
            edge("Top", "align.vertical.top", "top"), edge("Middle", "align.vertical.center", "middle"), edge("Bottom", "align.vertical.bottom", "bottom"),
        ])
    }

    /// For the selected layers, which were just clicked.
    func layers(_ layers: [StudioState.LayerInfo]) -> NSMenu {
        let one = layers.count == 1 ? layers.first : nil
        let unlocked = !layers.allSatisfy(\.locked), visible = layers.allSatisfy(\.visible)
        let grouped = layers.contains { $0.style?.groupID != nil }
        let all = one == nil ? " All" : ""
        var items: [NSMenuItem] = []
        if let one, one.isMedia, !one.isEmptyImageSlot {
            items.append(item("Adjust Crop", "crop", "crop", ["layer": one.id]))
            if model.canTrim(one) { items.append(item("Trim Video…", "scissors", "beginTrim", ["layer": one.id])) }
        }
        if layers.allSatisfy({ $0.isMedia && !$0.isEmptyImageSlot }) {
            let blended = one == nil && layers.allSatisfy { $0.style?.groupKind == .blend }
            items.append(item(blended ? "Separate Photos" : "Blend Photos", "square.on.square", "blend"))
            let joins = layers.compactMap { $0.imageProperties.seamBlend }
            if joins.isEmpty || !joins.allSatisfy(\.isExposure) {
                items.append(item("Double Exposure", "square.2.layers.3d", "doubleExpose"))
            }
            items.append(.separator())
        }
        items += [
            item("Cut", "scissors", "cut"),
            item("Copy", "document.on.document", "copy"),
            item("Paste", "document.on.clipboard", "paste"),
            item("Duplicate", "plus.square.on.square", "duplicate"),
            item("Delete", "trash", "delete"),
            .separator(),
        ]
        if one == nil, !grouped { items.append(item("Group", "square.on.square.dashed", "group")) }
        if one != nil, grouped { items.append(item("Select Group", "square.on.square.dashed", "selectParent")) }
        if grouped { items.append(item("Ungroup", "square.on.square.squareshape.controlhandles", "ungroup")) }
        if one == nil || grouped { items.append(.separator()) }
        items.append(submenu("Arrange", "square.3.layers.3d", [
            item("Bring to Front", nil, "order", ["value": "front"]), item("Bring Forward", nil, "order", ["value": "forward"]),
            item("Send Backward", nil, "order", ["value": "backward"]), item("Send to Back", nil, "order", ["value": "back"]),
        ]))
        if one == nil { items.append(align(toSlide: false, enabled: unlocked)) }
        items += [
            align(toSlide: true, enabled: unlocked),
            .separator(),
            item((unlocked ? "Lock" : "Unlock") + all, unlocked ? "lock" : "lock.open", "lock"),
            item((visible ? "Hide" : "Show") + all, visible ? "eye.slash" : "eye", "hide"),
        ]
        return menu(items)
    }

    /// For an empty part of the canvas.
    func slide(of count: Int) -> NSMenu {
        menu([
            item("New Slide After", "plus.rectangle", "addSlide"),
            item("Duplicate Slide", "plus.rectangle.on.rectangle", "duplicateSlide"),
            item("Delete Slide", "trash", enabled: count > 1, "deleteSlide"),
            .separator(),
            item("Add Text", "textformat", "addText"),
            item("Add Rectangle", "rectangle", "addShape", ["value": "rect"]),
            item("Add Ellipse", "oval", "addShape", ["value": "ellipse"]),
            item("Import Media…", "photo.badge.plus", "import"),
            item("Paste", "document.on.clipboard", "paste"),
            .separator(),
            item("Apply Background to All Slides", "square.grid.3x1.below.line.grid.1x2", enabled: count > 1, "backgroundAll"),
            item("Export Slide…", "square.and.arrow.up", "exportSlide"),
        ])
    }
}

/// Opens the menu for the layers whose IDs are in a JSON array, or for the slide if it's empty.
@MainActor @_cdecl("studio_canvas_menu")
public func studioCanvasMenu(_ id: UInt64, _ json: UnsafePointer<UInt8>, _ count: Int, _ x: Double, _ y: Double) {
    let ids = (try? JSONDecoder().decode(Set<String>.self, from: Data(bytes: json, count: count))) ?? []
    // An open menu runs the event loop, which GPUI can't have happen inside its own click handler.
    // The main queue would hold up the editor's work until the menu closed, so this doesn't use it.
    RunLoop.main.perform {
        MainActor.assumeIsolated {
            guard let model = StudioModel.open[id], let content = model.window?.contentView else { return }
            let layers = model.layers.filter { ids.contains($0.id) }
            guard layers.count == ids.count else { return }
            let menus = CanvasMenu(model: model)
            let menu = layers.isEmpty ? menus.slide(of: model.slides.count) : menus.layers(layers)
            menu.popUp(positioning: nil, at: NSPoint(x: x, y: content.bounds.height - y), in: content)
        }
    }
}

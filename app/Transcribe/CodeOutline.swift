import AppKit
import SwiftUI
import TranscribeKit

/// A code the user is naming in the outline before it is one: under a code, or among the main codes (nil).
struct NewCode: Equatable {
    var parent: UUID?
}

/// The codebook as an outline, as Finder lists folders: each code with its number of passages, a zero fainter. A code
/// is renamed in place (Return, a double-click, or Rename), dragged between codes or onto one to become its subcode,
/// and deleted with the Delete key or the context menu. AppKit's outline, as SwiftUI's has no drop between rows of
/// different levels.
struct CodeOutline: NSViewRepresentable {
    struct Row: Equatable {
        let id: UUID
        let parent: UUID?
        let name: String
        /// Passages with the code or one of its subcodes (`Project.counts()`).
        let count: Int
    }

    let document: ProjectDocument
    /// The codes in the project's order, which is the outline's.
    let rows: [Row]
    @Binding var selection: UUID?
    /// A code being named, shown as an empty row being edited until it has a name.
    @Binding var adding: NewCode?
    /// Whether a name is being typed, so the Edit menu's Undo undoes the typing.
    @Binding var editingName: Bool
    /// Asks before deleting a code.
    let delete: (UUID) -> Void
    @Environment(\.undoManager) private var undoManager

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = CodeOutlineView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("code"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.headerView = nil
        outline.style = .sourceList
        // The source list's own grey is the sidebar's; beside it the outline keeps the control background.
        outline.backgroundColor = .clear
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.registerForDraggedTypes([.code])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setAccessibilityLabel(String(localized: "Codes"))
        let coordinator = context.coordinator
        outline.dataSource = coordinator
        outline.delegate = coordinator
        outline.target = coordinator
        outline.doubleAction = #selector(Coordinator.doubleClicked)
        outline.coordinator = coordinator
        let menu = NSMenu()
        menu.delegate = coordinator
        outline.menu = menu
        coordinator.outline = outline
        let scrollView = NSScrollView()
        scrollView.documentView = outline
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        coordinator.update(self)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
        /// A row: a code, or the code being named (no id). One object per code, as the outline knows rows by identity.
        final class Node: NSObject {
            let id: UUID?
            init(id: UUID?) { self.id = id }
        }

        private(set) var view: CodeOutline
        weak var outline: CodeOutlineView?
        private var rows: [UUID: Row] = [:]
        private var order: [Row] = []
        private var nodes: [UUID: Node] = [:]
        private let pending = Node(id: nil)
        private var adding: NewCode?
        /// The codes the user collapsed; every other code shows its subcodes.
        private var collapsed: Set<UUID> = []
        /// Set while the outline is changed from the view, so that is not reported back as the user's doing.
        private var updating = false
        /// A reload that waits for the name being typed.
        private var needsReload = false

        init(_ view: CodeOutline) {
            self.view = view
        }

        var project: Project { view.document.project }

        func update(_ view: CodeOutline) {
            self.view = view
            guard let outline else { return }
            if view.rows != order || view.adding != adding {
                // Reloading would end the typing; it waits for it.
                if outline.currentEditor() != nil, adding == view.adding {
                    needsReload = true
                } else {
                    reload()
                }
            }
            select(view.selection)
        }

        private func reload() {
            guard let outline else { return }
            needsReload = false
            let starts = view.adding != nil && adding != view.adding
            order = view.rows
            adding = view.adding
            rows = Dictionary(order.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            nodes = Dictionary(order.map { ($0.id, nodes[$0.id] ?? Node(id: $0.id)) }, uniquingKeysWith: { first, _ in first })
            updating = true
            outline.reloadData()
            outline.expandItem(nil, expandChildren: true)
            for id in collapsed { if let node = nodes[id] { outline.collapseItem(node) } }
            updating = false
            if starts {
                if let parent = adding?.parent, let node = nodes[parent] {
                    collapsed.remove(parent)
                    outline.expandItem(node)
                }
                // On the next turn: an outline just made is not in its window yet, and only there can it take typing.
                DispatchQueue.main.async { [weak self] in
                    guard let self, let outline = self.outline else { return }
                    let row = outline.row(forItem: self.pending)
                    guard row >= 0 else { return }
                    outline.scrollRowToVisible(row)
                    outline.editColumn(0, row: row, with: nil, select: true)
                }
            }
        }

        private func select(_ id: UUID?) {
            guard let outline else { return }
            let row = id.flatMap { nodes[$0] }.map { outline.row(forItem: $0) } ?? -1
            guard row != outline.selectedRow else { return }
            updating = true
            if row >= 0 {
                outline.selectRowIndexes([row], byExtendingSelection: false)
                outline.scrollRowToVisible(row)
            } else {
                outline.deselectAll(nil)
            }
            updating = false
        }

        private func children(of item: Any?) -> [Node] {
            let node = item as? Node
            guard node !== pending else { return [] }
            let parent = node?.id
            var out = order.filter { $0.parent == parent }.compactMap { nodes[$0.id] }
            if let adding, adding.parent == parent { out.append(pending) }
            return out
        }

        /// The code of a row of the outline.
        private func code(at row: Int) -> UUID? {
            guard row >= 0 else { return nil }
            return (outline?.item(atRow: row) as? Node)?.id
        }

        // MARK: Rows

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            children(of: item).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            children(of: item)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            !children(of: item).isEmpty
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node else { return nil }
            let cell = outlineView.makeView(withIdentifier: CodeCell.identifier, owner: nil) as? CodeCell ?? CodeCell()
            let row = node.id.flatMap { rows[$0] }
            cell.textField?.stringValue = row?.name ?? ""
            cell.textField?.delegate = self
            cell.show(count: row?.count)
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let outline else { return }
            let id = code(at: outline.selectedRow)
            if view.selection != id { view.selection = id }
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !updating, let id = (notification.userInfo?["NSObject"] as? Node)?.id else { return }
            collapsed.insert(id)
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !updating, let id = (notification.userInfo?["NSObject"] as? Node)?.id else { return }
            collapsed.remove(id)
        }

        // MARK: Naming

        /// Starts renaming a code in place.
        func rename(_ id: UUID) {
            guard let outline, let node = nodes[id] else { return }
            let row = outline.row(forItem: node)
            guard row >= 0 else { return }
            outline.selectRowIndexes([row], byExtendingSelection: false)
            outline.editColumn(0, row: row, with: nil, select: true)
        }

        @objc func doubleClicked() {
            guard let outline, let id = code(at: outline.clickedRow) else { return }
            rename(id)
        }

        /// The change a name typed in a row makes: a new code, or a code renamed; nil when it changes nothing.
        private func change(for field: NSTextField) -> ProjectChange? {
            guard let outline, let node = outline.item(atRow: outline.row(for: field)) as? Node else { return nil }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = node.id else {
                return name.isEmpty ? nil : .newCode(Code(name: name, parent: adding?.parent))
            }
            guard !name.isEmpty, name != rows[id]?.name else { return nil }
            return .renameCode(id, name)
        }

        /// A name the project refuses, such as one a sibling has, keeps the field open.
        func control(_ control: NSControl, textShouldEndEditing fieldEditor: NSText) -> Bool {
            guard let field = control as? NSTextField, let change = change(for: field) else { return true }
            do {
                try view.document.apply(change, by: .user, dryRun: true, undoManager: view.undoManager)
                return true
            } catch {
                NSSound.beep()
                return false
            }
        }

        /// Esc leaves the name as it was, and a code being named unmade, whatever the field holds.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)), let field = control as? NSTextField, let outline else {
                return false
            }
            let row = outline.row(for: field)
            field.abortEditing()
            view.editingName = false
            if (outline.item(atRow: row) as? Node) === pending {
                view.adding = nil
            } else if let id = code(at: row) {
                field.stringValue = rows[id]?.name ?? ""
            }
            outline.window?.makeFirstResponder(outline)
            if needsReload { DispatchQueue.main.async { [weak self] in self?.reload() } }
            return true
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            view.editingName = true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            view.editingName = false
            guard let field = notification.object as? NSTextField else { return }
            let cancelled = (notification.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.cancel.rawValue
            let change = cancelled ? nil : change(for: field)
            if let change, case .newCode(let code) = change {
                view.adding = nil
                if (try? view.document.apply(change, by: .user, undoManager: view.undoManager)) != nil { view.selection = code.id }
            } else if let change {
                _ = try? view.document.apply(change, by: .user, undoManager: view.undoManager)
            } else if adding != nil, (outline?.item(atRow: outline?.row(for: field) ?? -1) as? Node) === pending {
                view.adding = nil
            } else if let outline, let id = code(at: outline.row(for: field)) {
                // Emptied or cancelled: the name it has.
                field.stringValue = rows[id]?.name ?? ""
            }
            if needsReload { DispatchQueue.main.async { [weak self] in self?.reload() } }
        }

        // MARK: Moving

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
            guard let id = (item as? Node)?.id else { return nil }
            let pasteboardItem = NSPasteboardItem()
            pasteboardItem.setString(id.uuidString, forType: .code)
            return pasteboardItem
        }

        /// The move a drop makes: between codes, among their siblings; onto a code, last among its subcodes.
        private func move(_ info: any NSDraggingInfo, onto item: Any?, at index: Int) -> ProjectChange? {
            guard let string = info.draggingPasteboard.string(forType: .code), let id = UUID(uuidString: string) else { return nil }
            let parent = (item as? Node)?.id
            guard item == nil || parent != nil else { return nil }
            return project.move(id, under: parent, at: index == NSOutlineViewDropOnItemIndex ? nil : index)
        }

        func outlineView(
            _ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int
        ) -> NSDragOperation {
            guard let move = move(info, onto: item, at: index),
                (try? view.document.apply(move, by: .user, dryRun: true, undoManager: view.undoManager)) != nil
            else { return [] }
            return .move
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            guard let move = move(info, onto: item, at: index),
                (try? view.document.apply(move, by: .user, undoManager: view.undoManager)) != nil
            else { return false }
            if let parent = (item as? Node)?.id { collapsed.remove(parent) }
            return true
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outline else { return }
            guard let id = code(at: outline.clickedRow) else {
                menu.addItem(item(String(localized: "New Code")) { [weak self] in self?.view.adding = NewCode(parent: nil) })
                return
            }
            menu.addItem(item(String(localized: "Rename")) { [weak self] in self?.rename(id) })
            menu.addItem(item(String(localized: "New Subcode")) { [weak self] in self?.view.adding = NewCode(parent: id) })
            menu.addItem(.separator())
            menu.addItem(item(String(localized: "Delete")) { [weak self] in self?.view.delete(id) })
        }

        private func item(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            let target = MenuAction(action)
            item.target = target
            item.representedObject = target
            return item
        }

        // MARK: Keys

        /// Return renames the selected code, Delete deletes it.
        func key(_ event: NSEvent) -> Bool {
            guard let outline, let id = code(at: outline.selectedRow) else { return false }
            switch event.keyCode {
            case 36, 76:
                rename(id)
            case 51, 117:
                view.delete(id)
            default:
                return false
            }
            return true
        }
    }
}

/// The outline, which hands Return and Delete to its coordinator, and tells it when a name starts being typed.
final class CodeOutlineView: NSOutlineView {
    weak var coordinator: CodeOutline.Coordinator?

    override func editColumn(_ column: Int, row: Int, with event: NSEvent?, select: Bool) {
        super.editColumn(column, row: row, with: event, select: select)
        if (view(atColumn: column, row: row, makeIfNecessary: false) as? NSTableCellView)?.textField?.currentEditor() != nil {
            coordinator?.view.editingName = true
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, coordinator?.key(event) == true { return }
        super.keyDown(with: event)
    }
}

/// A code's row: its name, editable, and its number of passages.
final class CodeCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("CodeCell")
    private let count = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        let name = NSTextField(string: "")
        name.isEditable = true
        name.isBordered = false
        name.drawsBackground = false
        name.focusRingType = .none
        name.lineBreakMode = .byTruncatingTail
        name.usesSingleLineMode = true
        name.cell?.truncatesLastVisibleLine = true
        name.font = .preferredFont(forTextStyle: .body)
        count.font = .monospacedDigits(.preferredFont(forTextStyle: .body))
        count.alignment = .right
        for view in [name, count] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        count.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Space.xxs),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            count.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: Space.s),
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Space.xs),
            count.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
        ])
        textField = name
    }

    required init?(coder: NSCoder) { nil }

    /// The number, Foundation-formatted, a zero fainter as the absence of passages; none for a code being named.
    func show(count number: Int?) {
        count.stringValue = number.map { $0.formatted() } ?? ""
        isZero = number == 0
        colorCount()
        count.setAccessibilityLabel(number.map { String(localized: "\($0) passages") })
    }

    private var isZero = false

    /// On the focused selection's accent the label colours lose their contrast; the selected text's colour keeps it.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { colorCount() }
    }

    private func colorCount() {
        count.textColor = backgroundStyle == .emphasized
            ? .alternateSelectedControlTextColor.withAlphaComponent(isZero ? 0.55 : 0.85)
            : (isZero ? .tertiaryLabelColor : .secondaryLabelColor)
    }
}

/// A menu item's action, kept alive by the item.
final class MenuAction: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run() { action() }
}

extension NSPasteboard.PasteboardType {
    /// A code dragged in the outline, by its id.
    static let code = NSPasteboard.PasteboardType("app.rigo.code")
}

extension NSFont {
    /// The font with digits of one width, so counts line up and do not move.
    static func monospacedDigits(_ font: NSFont) -> NSFont {
        let descriptor = font.fontDescriptor.addingAttributes([
            .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]],
        ])
        return NSFont(descriptor: descriptor, textTransform: nil) ?? font
    }
}

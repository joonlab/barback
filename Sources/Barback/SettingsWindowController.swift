//
//  SettingsWindowController.swift
//  Barback
//
//  설정 창. 메뉴바에 항상 보일 item 과 그 순서를 정한다.
//  위 목록(항상 보임)은 위 = 왼쪽 순서이고 드래그로 바꾼다. 바꾸면 바로 저장하고 메뉴바에 반영한다.
//

import Cocoa

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case header(String)
        case pinned(id: String, item: BarItem?)
        case hidden(BarItem)
    }

    var onChange: (() -> Void)?
    var onArrangeNow: (() -> Void)?
    var onHotkeyChange: (() -> Void)?

    private var window: NSWindow?
    private var tableView: NSTableView!
    private var capacityLabel: NSTextField!
    private var statusLabel: NSTextField!
    private var autoCheck: NSButton!
    private var hotkeyCheck: NSButton!
    private var rows: [Row] = []
    private var snapshot = BarSnapshot.empty
    private var fits = Set<String>()

    private static let dragType = NSPasteboard.PasteboardType("com.joonlab.barback.row")

    var isOpen: Bool { window?.isVisible ?? false }

    func show(snapshot: BarSnapshot) {
        if window == nil { buildWindow() }
        update(snapshot: snapshot)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func update(snapshot: BarSnapshot) {
        self.snapshot = snapshot
        guard window != nil else { return }
        rebuildRows()
    }

    func reloadImages() {
        guard isOpen else { return }
        tableView.reloadData()
    }

    func setStatus(_ text: String) { statusLabel?.stringValue = text }

    // MARK: - 창

    private func buildWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 640),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Barback 설정"
        w.delegate = self
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 420, height: 420)
        w.center()

        let hint = NSTextField(wrappingLabelWithString:
            "항상 보임에 둔 아이콘만 메뉴바에 정한 순서대로 남고, 나머지는 Barback 패널에서 엽니다. 위쪽이 메뉴바의 왼쪽입니다.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        capacityLabel = NSTextField(wrappingLabelWithString: "")
        capacityLabel.font = .systemFont(ofSize: 11, weight: .medium)
        capacityLabel.isSelectable = false

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTableView()
        tv.headerView = nil
        tv.style = .inset
        tv.selectionHighlightStyle = .none
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        col.resizingMask = .autoresizingMask
        tv.addTableColumn(col)
        tv.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tv.dataSource = self
        tv.delegate = self
        tv.registerForDraggedTypes([Self.dragType])
        tv.draggingDestinationFeedbackStyle = .gap
        scroll.documentView = tv
        tableView = tv

        autoCheck = NSButton(checkboxWithTitle: "배치가 어긋나면 자동으로 되돌리기", target: self, action: #selector(toggleAuto))
        hotkeyCheck = NSButton(checkboxWithTitle: "⌥⌘B 로 패널 열기", target: self, action: #selector(toggleHotkey))
        autoCheck.state = LayoutStore.shared.autoArrange ? .on : .off
        hotkeyCheck.state = LayoutStore.shared.hotkeyEnabled ? .on : .off

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        let arrange = NSButton(title: "지금 정렬", target: self, action: #selector(arrangeTapped))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttonRow = NSStackView(views: [statusLabel, spacer, arrange])
        buttonRow.orientation = .horizontal

        let stack = NSStackView(views: [hint, capacityLabel, scroll, autoCheck, hotkeyCheck, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        let content = w.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            capacityLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
        window = w
    }

    // MARK: - 목록

    private func rebuildRows() {
        let pinned = LayoutStore.shared.pinned
        let pinnedSet = Set(pinned)
        let reserved = snapshot.items.filter { $0.isSystemPlaced }.reduce(0) { $0 + $1.frame.width }
        fits = LayoutEngine.shared.fitting(snap: snapshot, pinned: pinned, extra: reserved)
        var out: [Row] = [.header("항상 보임 (위 = 왼쪽, 드래그로 순서 변경. 자리가 모자라면 위쪽부터 숨김)")]
        for id in pinned { out.append(.pinned(id: id, item: snapshot.item(forID: id))) }
        out.append(.header("숨김 (패널에서 열기)"))
        let hidden = snapshot.items
            .filter { $0.role == .normal && !pinnedSet.contains($0.id) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        for item in hidden { out.append(.hidden(item)) }
        rows = out
        tableView.reloadData()
        updateCapacity()
    }

    private func updateCapacity() {
        let pinnedSet = Set(LayoutStore.shared.pinned)
        let fixed = snapshot.items.filter { $0.role == .fixed }.reduce(0) { $0 + $1.frame.width }
        let own = snapshot.ownIcon?.frame.width ?? 0
        let pinnedWidth = snapshot.items.filter { pinnedSet.contains($0.id) }.reduce(0) { $0 + $1.frame.width }
        let used = fixed + own + pinnedWidth
        var text: String
        if let limit = BarScanner.notchLimit {
            text = "고정한 아이콘 폭 \(Int(used))pt / 한도 \(Int(limit))pt (내장 디스플레이의 노치 오른쪽 공간. 시계·제어 센터·Barback 아이콘 포함)"
            if used > limit {
                let hiddenCount = LayoutStore.shared.pinned.filter { id in snapshot.item(forID: id) != nil && !fits.contains(id) }.count
                text += "\n\(Int(used - limit))pt 넘쳐서 위쪽 \(hiddenCount)개는 숨김 구역에 둡니다. 꼭 보여야 하는 아이콘을 아래쪽으로 옮기세요."
                capacityLabel.textColor = .systemOrange
            } else {
                capacityLabel.textColor = .labelColor
            }
        } else {
            text = "고정한 아이콘 폭 \(Int(used))pt"
            capacityLabel.textColor = .labelColor
        }
        if !snapshot.disallowedApps.isEmpty {
            text += "\n시스템 설정 > 메뉴 막대에서 꺼 둔 앱 \(snapshot.disallowedApps.count)개는 목록에 나오지 않습니다."
        }
        capacityLabel.maximumNumberOfLines = 4
        capacityLabel.stringValue = text
    }

    private func commit(_ pinned: [String]) {
        LayoutStore.shared.pinned = pinned
        rebuildRows()
        setStatus("저장했습니다. 메뉴바에 반영하는 중…")
        onChange?()
    }

    // MARK: - 동작

    @objc private func toggleAuto() { LayoutStore.shared.autoArrange = (autoCheck.state == .on); onChange?() }
    @objc private func toggleHotkey() { LayoutStore.shared.hotkeyEnabled = (hotkeyCheck.state == .on); onHotkeyChange?() }
    @objc private func arrangeTapped() { setStatus("정렬하는 중…"); onArrangeNow?() }

    fileprivate func togglePin(row: Int) {
        guard rows.indices.contains(row) else { return }
        var pinned = LayoutStore.shared.pinned
        switch rows[row] {
        case .pinned(let id, _): pinned.removeAll { $0 == id }
        case .hidden(let item): pinned.insert(item.id, at: 0)
        case .header: return
        }
        commit(pinned)
    }

    // MARK: - NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return 26 }
        return 38
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let id = NSUserInterfaceItemIdentifier("header")
            let label = (tableView.makeView(withIdentifier: id, owner: self) as? NSTextField) ?? {
                let l = NSTextField(labelWithString: "")
                l.identifier = id
                l.font = .systemFont(ofSize: 11, weight: .semibold)
                l.textColor = .secondaryLabelColor
                return l
            }()
            label.stringValue = title
            return label
        case .pinned(let id, let item):
            let cell = makeCell(tableView)
            cell.configure(item: item, fallbackName: Self.name(fromID: id), pinned: true, fits: fits.contains(id), row: row, owner: self)
            return cell
        case .hidden(let item):
            let cell = makeCell(tableView)
            cell.configure(item: item, fallbackName: "", pinned: false, fits: true, row: row, owner: self)
            return cell
        }
    }

    private func makeCell(_ tableView: NSTableView) -> SettingsRowView {
        let id = NSUserInterfaceItemIdentifier("item")
        return (tableView.makeView(withIdentifier: id, owner: self) as? SettingsRowView) ?? SettingsRowView(reuseID: id)
    }

    /// 지금 실행 중이 아닌 앱의 item 은 저장된 식별 문자열에서 이름을 만든다.
    private static func name(fromID id: String) -> String {
        let owner = id.split(separator: "|").first.map(String.init) ?? id
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: owner) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return (owner as NSString).lastPathComponent
    }

    // 드래그: 항상 보임 안에서만 순서를 바꾼다.
    private var pinnedRange: Range<Int> { 1..<(1 + LayoutStore.shared.pinned.count) }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard pinnedRange.contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.dragType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard dropOperation == .above, row >= pinnedRange.lowerBound, row <= pinnedRange.upperBound else { return [] }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let s = info.draggingPasteboard.string(forType: Self.dragType), let from = Int(s),
              pinnedRange.contains(from) else { return false }
        var pinned = LayoutStore.shared.pinned
        let fromIndex = from - 1
        var toIndex = row - 1
        let moved = pinned.remove(at: fromIndex)
        if fromIndex < toIndex { toIndex -= 1 }
        pinned.insert(moved, at: max(0, min(toIndex, pinned.count)))
        commit(pinned)
        return true
    }
}

// MARK: - 행

@MainActor
private final class SettingsRowView: NSTableCellView {
    private let chip = NSView()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private weak var owner: SettingsWindowController?
    private var row = 0

    init(reuseID: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = reuseID
        chip.wantsLayer = true
        chip.layer?.cornerRadius = 6
        icon.imageScaling = .scaleProportionallyDown
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 10)
        detail.textColor = .secondaryLabelColor
        button.bezelStyle = .inline
        button.controlSize = .small
        button.target = self
        button.action = #selector(tapped)
        for v in [chip, icon, label, detail, button] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            chip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            chip.centerYAnchor.constraint(equalTo: centerYAnchor),
            chip.widthAnchor.constraint(equalToConstant: 64),
            chip.heightAnchor.constraint(equalToConstant: 28),
            icon.centerXAnchor.constraint(equalTo: chip.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            icon.widthAnchor.constraint(lessThanOrEqualToConstant: 60),
            icon.heightAnchor.constraint(equalToConstant: 26),
            label.leadingAnchor.constraint(equalTo: chip.trailingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
            detail.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -8),
            detail.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 58),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(item: BarItem?, fallbackName: String, pinned: Bool, fits: Bool, row: Int, owner: SettingsWindowController) {
        self.owner = owner
        self.row = row
        chip.layer?.backgroundColor = (IconStore.shared.lightGlyphs
            ? NSColor(calibratedWhite: 0.16, alpha: 1) : NSColor(calibratedWhite: 0.9, alpha: 1)).cgColor
        if let item {
            icon.image = IconStore.shared.image(for: item).image
            label.stringValue = item.displayName
            label.textColor = .labelColor
            if pinned {
                detail.stringValue = fits ? "\(Int(item.frame.width))pt" : "\(Int(item.frame.width))pt · 자리가 없어 숨김"
                detail.textColor = fits ? .secondaryLabelColor : .systemOrange
            } else {
                detail.stringValue = ""
            }
        } else {
            icon.image = NSImage(systemSymbolName: "moon.zzz", accessibilityDescription: nil)
            label.stringValue = fallbackName
            label.textColor = .secondaryLabelColor
            detail.stringValue = "실행 중이 아님"
            detail.textColor = .secondaryLabelColor
        }
        button.title = pinned ? "숨기기" : "보이기"
    }

    @objc private func tapped() { owner?.togglePin(row: row) }
}

//
//  RevealPanel.swift
//  Barback
//
//  메뉴바 아래에 뜨는 패널. 숨김 구역의 item 을 그림으로 늘어놓는다.
//  - 가진 그림으로 바로 뜨고, 새 캡처가 끝나면 그림만 바뀐다.
//  - 글자를 치면 이름으로 걸러지고, 화살표·Return·Esc 로 조작한다.
//  - 우클릭으로 "항상 보이게 고정"을 고른다.
//

import Cocoa

@MainActor
final class RevealPanel: NSPanel, NSSearchFieldDelegate, NSWindowDelegate {
    /// (고른 item, 우클릭 여부)
    var onPick: ((BarItem, Bool) -> Void)?
    var onPin: ((BarItem) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?
    private(set) var lastClosed = Date.distantPast

    private var allItems: [BarItem] = []
    private var shown: [BarItem] = []
    private var cells: [ItemCell] = []
    private var selectedIndex = 0
    private var outsideMonitor: Any?
    private weak var anchor: NSStatusBarButton?

    private let background = NSView()
    private let search = NSSearchField()
    private let grid = FlippedView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let gear = NSButton()

    private let contentWidth: CGFloat = 432
    private let pad: CGFloat = 10
    private let rowHeight: CGFloat = 34

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 432, height: 120),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .mainMenu + 1
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        delegate = self

        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 0.5
        contentView = background

        search.placeholderString = "이름으로 찾기"
        search.font = .systemFont(ofSize: 12)
        search.controlSize = .small
        search.focusRingType = .none
        search.delegate = self
        search.sendsSearchStringImmediately = true
        background.addSubview(search)

        background.addSubview(grid)

        nameLabel.font = .systemFont(ofSize: 11)
        nameLabel.lineBreakMode = .byTruncatingTail
        background.addSubview(nameLabel)

        gear.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "설정")
        gear.isBordered = false
        gear.imageScaling = .scaleProportionallyDown
        gear.target = self
        gear.action = #selector(openSettings)
        gear.toolTip = "설정"
        background.addSubview(gear)

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    override var canBecomeKey: Bool { true }

    // MARK: - 열기·닫기

    func present(items: [BarItem], anchor: NSStatusBarButton?) {
        self.anchor = anchor
        search.stringValue = ""
        selectedIndex = 0
        applyTheme()
        setItems(items)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(search)
        installOutsideMonitor()
        onVisibilityChange?(true)
    }

    /// 열려 있는 동안 배치가 바뀌었을 때. 검색어와 선택은 유지한다.
    func update(items: [BarItem]) {
        guard isVisible else { return }
        // 구성이 같으면 칸을 다시 만들지 않는다(다시 만들면 열려 있는 우클릭 메뉴와 누르던 칸이 사라진다).
        if Set(items.map { $0.id }) == Set(allItems.map { $0.id }), items.count == allItems.count { return }
        let selectedID = shown.indices.contains(selectedIndex) ? shown[selectedIndex].id : nil
        setItems(items)
        if let selectedID, let i = shown.firstIndex(where: { $0.id == selectedID }) { select(i) }
    }

    /// 새 캡처가 끝났을 때 그림만 바꾼다.
    func reloadImages() {
        guard isVisible else { return }
        let before = cells.map { $0.frame.width }
        applyTheme()
        for cell in cells { cell.loadImage() }
        // 폭이 달라진 칸이 있으면 다시 배치한다.
        if before != cells.map({ $0.preferredWidth }) { layoutCells() }
    }

    func dismiss() {
        guard isVisible else { return }
        removeOutsideMonitor()
        orderOut(nil)
        lastClosed = Date()
        onVisibilityChange?(false)
    }

    @objc private func spaceChanged() { dismiss() }
    func windowDidResignKey(_ notification: Notification) { dismiss() }

    private func installOutsideMonitor() {
        removeOutsideMonitor()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.dismiss() }
        }
    }

    private func removeOutsideMonitor() {
        if let m = outsideMonitor { NSEvent.removeMonitor(m); outsideMonitor = nil }
    }

    // MARK: - 내용

    private func applyTheme() {
        let dark = IconStore.shared.lightGlyphs
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        background.layer?.backgroundColor = (dark ? NSColor(calibratedWhite: 0.13, alpha: 1) : NSColor(calibratedWhite: 0.94, alpha: 1)).cgColor
        background.layer?.borderColor = (dark ? NSColor(calibratedWhite: 1, alpha: 0.14) : NSColor(calibratedWhite: 0, alpha: 0.14)).cgColor
        nameLabel.textColor = .secondaryLabelColor
        gear.contentTintColor = .secondaryLabelColor
    }

    private func setItems(_ items: [BarItem]) {
        allItems = items.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        rebuild()
    }

    private func rebuild() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        shown = query.isEmpty ? allItems : allItems.filter {
            $0.displayName.lowercased().contains(query) || $0.appName.lowercased().contains(query)
                || ($0.key?.owner.lowercased().contains(query) ?? false)
        }
        cells.forEach { $0.removeFromSuperview() }
        cells = shown.enumerated().map { index, item in
            let cell = ItemCell(item: item)
            cell.onClick = { [weak self] right in self?.pick(index, right: right) }
            cell.onHover = { [weak self] in self?.select(index) }
            cell.onPin = { [weak self] in
                guard let self else { return }
                self.dismiss()
                self.onPin?(item)
            }
            grid.addSubview(cell)
            return cell
        }
        selectedIndex = min(selectedIndex, max(0, shown.count - 1))
        layoutCells()
    }

    private func layoutCells() {
        let innerWidth = contentWidth - pad * 2
        var x: CGFloat = 0, y: CGFloat = 0
        for cell in cells {
            let w = cell.preferredWidth
            if x > 0, x + w > innerWidth { x = 0; y += rowHeight + 2 }
            cell.frame = NSRect(x: x, y: y, width: w, height: rowHeight)
            x += w + 2
        }
        let gridHeight = cells.isEmpty ? rowHeight : y + rowHeight
        let searchHeight: CGFloat = 22, footerHeight: CGFloat = 18
        let total = pad + searchHeight + 8 + gridHeight + 6 + footerHeight + pad - 2

        let oldTop = frame.maxY
        setContentSize(NSSize(width: contentWidth, height: total))
        background.frame = NSRect(x: 0, y: 0, width: contentWidth, height: total)
        search.frame = NSRect(x: pad, y: total - pad - searchHeight, width: innerWidth, height: searchHeight)
        grid.frame = NSRect(x: pad, y: pad - 2 + footerHeight + 6, width: innerWidth, height: gridHeight)
        nameLabel.frame = NSRect(x: pad + 2, y: pad - 2, width: innerWidth - 26, height: footerHeight)
        gear.frame = NSRect(x: contentWidth - pad - 18, y: pad - 3, width: 18, height: 18)
        position(keepingTop: isVisible ? oldTop : nil)

        if cells.isEmpty {
            nameLabel.stringValue = allItems.isEmpty ? "숨겨진 아이콘이 없습니다" : "찾는 아이콘이 없습니다"
        }
        select(selectedIndex)
    }

    private func position(keepingTop top: CGFloat?) {
        let screen = anchor?.window?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        var x = (anchor?.window?.frame.maxX ?? screen.visibleFrame.maxX) - frame.width
        x = max(screen.visibleFrame.minX + 8, min(x, screen.visibleFrame.maxX - frame.width - 8))
        let topY = top ?? (screen.visibleFrame.maxY - 4)
        setFrameOrigin(NSPoint(x: x, y: topY - frame.height))
    }

    // MARK: - 선택·실행

    private func select(_ index: Int) {
        guard !cells.isEmpty else { return }
        selectedIndex = max(0, min(index, cells.count - 1))
        for (i, cell) in cells.enumerated() { cell.isSelected = (i == selectedIndex) }
        nameLabel.stringValue = shown[selectedIndex].displayName
    }

    private func pick(_ index: Int, right: Bool) {
        guard shown.indices.contains(index) else { return }
        let item = shown[index]
        dismiss()
        onPick?(item, right)
    }

    /// 위아래 줄에서 가로 위치가 가장 가까운 칸으로.
    private func moveVertically(_ direction: CGFloat) {
        guard cells.indices.contains(selectedIndex) else { return }
        let current = cells[selectedIndex].frame
        let targetY = current.minY + direction * (rowHeight + 2)
        let candidates = cells.enumerated().filter { abs($0.element.frame.minY - targetY) < 1 }
        if let best = candidates.min(by: { abs($0.element.frame.midX - current.midX) < abs($1.element.frame.midX - current.midX) }) {
            select(best.offset)
        }
    }

    @objc private func openSettings() {
        dismiss()
        onOpenSettings?()
    }

    func controlTextDidChange(_ obj: Notification) {
        selectedIndex = 0
        rebuild()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.insertTab(_:)):
            select(selectedIndex + 1); return true
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.insertBacktab(_:)):
            select(selectedIndex - 1); return true
        case #selector(NSResponder.moveDown(_:)):
            moveVertically(1); return true
        case #selector(NSResponder.moveUp(_:)):
            moveVertically(-1); return true
        case #selector(NSResponder.insertNewline(_:)):
            pick(selectedIndex, right: false); return true
        case #selector(NSResponder.cancelOperation(_:)):
            if search.stringValue.isEmpty { dismiss() } else { search.stringValue = ""; controlTextDidChange(Notification(name: NSControl.textDidChangeNotification)) }
            return true
        default:
            return false
        }
    }
}

// MARK: - 보조 뷰

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 패널의 한 칸. 메뉴바에서 캡처한 그림을 원래 크기로 보여 준다.
@MainActor
private final class ItemCell: NSView {
    let item: BarItem
    var onClick: ((Bool) -> Void)?
    var onHover: (() -> Void)?
    var onPin: (() -> Void)?
    private let imageView = NSImageView()
    private var tracking: NSTrackingArea?
    private(set) var preferredWidth: CGFloat = 36

    var isSelected = false {
        didSet {
            layer?.backgroundColor = isSelected
                ? NSColor.controlAccentColor.withAlphaComponent(0.32).cgColor : NSColor.clear.cgColor
        }
    }

    init(item: BarItem) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter
        addSubview(imageView)
        toolTip = item.displayName
        loadImage()
    }

    required init?(coder: NSCoder) { fatalError() }

    func loadImage() {
        let (image, captured) = IconStore.shared.image(for: item)
        imageView.image = image
        imageView.contentTintColor = captured ? nil : .secondaryLabelColor
        let w = captured ? image.size.width : 22
        preferredWidth = max(36, min(w + 6, 170))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        imageView.frame = bounds.insetBy(dx: 3, dy: 1)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.modifierFlags.contains(.control) { showMenu(event) } else { onClick?(event.modifierFlags.contains(.option)) }
    }

    override func rightMouseDown(with event: NSEvent) { showMenu(event) }

    private func showMenu(_ event: NSEvent) {
        let menu = NSMenu()
        let title = NSMenuItem(title: item.displayName, action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        let open = NSMenuItem(title: "열기", action: #selector(menuOpen), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let secondary = NSMenuItem(title: "우클릭 메뉴 열기", action: #selector(menuOpenRight), keyEquivalent: "")
        secondary.target = self
        menu.addItem(secondary)
        if item.key != nil, item.role == .normal {
            menu.addItem(.separator())
            let pin = NSMenuItem(title: "메뉴바에 항상 보이게 고정", action: #selector(menuPin), keyEquivalent: "")
            pin.target = self
            menu.addItem(pin)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func menuOpen() { onClick?(false) }
    @objc private func menuOpenRight() { onClick?(true) }
    @objc private func menuPin() { onPin?() }
}

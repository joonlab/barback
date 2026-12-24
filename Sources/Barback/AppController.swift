//
//  AppController.swift
//  Barback
//
//  메뉴바의 Barback 아이콘과 구분선을 만들고, 패널·설정·배치 엔진을 잇는다.
//

import Cocoa
import ApplicationServices

@MainActor
final class AppController: NSObject {
    private let statusItem: NSStatusItem
    private var divider: NSStatusItem?
    private let panel = RevealPanel()
    private let settings = SettingsWindowController()
    private let engine = LayoutEngine.shared
    private var snapshot = BarSnapshot.empty
    private var sectionsActive = false
    private var loggedWaiting = false
    private var ownHiddenCount = 0
    private var reexpandTries = 0

    private static let collapsedLength: CGFloat = 2
    private static let expandedLength: CGFloat = 10_000

    override init() {
        if LayoutStore.preferredPosition(BarScanner.iconName) == nil {
            LayoutStore.setPreferredPosition(0, BarScanner.iconName)
        }
        LayoutStore.markVisible(BarScanner.iconName)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = BarScanner.iconName
        super.init()
        configureIcon()
        wire()
    }

    func start() {
        // 구분선을 만들기 전에 지금 배치를 한 번 읽는다(처음 실행 때 무엇을 고정할지, 구분선을 어디 둘지 정한다).
        engine.queue.async { [self] in
            let first = BarScanner.snapshot(forceFullWalk: true)
            if CGPreflightScreenCaptureAccess() { IconStore.shared.refresh(first.items) }
            DispatchQueue.main.async { self.setUpSections(with: first) }
        }
    }

    private func configureIcon() {
        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "Barback")
        image?.isTemplate = true
        button.image = image
        button.target = self
        button.action = #selector(iconClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "Barback — 클릭: 숨긴 메뉴바 아이콘 보기"
    }

    private func wire() {
        engine.onSnapshot = { [weak self] snap in
            guard let self else { return }
            self.snapshot = snap
            self.checkOwnIcon(snap)
            self.panel.update(items: snap.panelItems)
            if self.settings.isOpen { self.settings.update(snapshot: snap) }
        }
        IconStore.shared.onUpdate = { [weak self] in
            self?.panel.reloadImages()
            self?.settings.reloadImages()
        }
        panel.onPick = { [weak self] item, right in self?.engine.activate(item, right: right) }
        panel.onPin = { [weak self] item in
            LayoutStore.shared.pin(item.id)
            self?.engine.requestArrange()
        }
        panel.onOpenSettings = { [weak self] in self?.openSettings() }
        panel.onVisibilityChange = { [weak self] visible in self?.engine.uiBusy = visible }
        settings.onChange = { [weak self] in self?.engine.requestArrange() }
        settings.onArrangeNow = { [weak self] in self?.arrangeNow() }
        settings.onHotkeyChange = { Hotkey.shared.setEnabled(LayoutStore.shared.hotkeyEnabled) }
        Hotkey.shared.action = { [weak self] in self?.togglePanel() }
        Hotkey.shared.setEnabled(LayoutStore.shared.hotkeyEnabled)
        let remote = DistributedNotificationCenter.default()
        remote.addObserver(self, selector: #selector(remoteToggle), name: Notification.Name("com.joonlab.barback.togglePanel"), object: nil)
        remote.addObserver(self, selector: #selector(openSettings), name: Notification.Name("com.joonlab.barback.openSettings"), object: nil)
        remote.addObserver(self, selector: #selector(arrangeNow), name: Notification.Name("com.joonlab.barback.arrangeNow"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screensChanged() { engine.noteDisplayChange() }
    @objc private func remoteToggle() { togglePanel() }

    // MARK: - 구역 나누기

    private func setUpSections(with first: BarSnapshot) {
        // 권한 두 가지가 다 있고, Barback 자신의 아이콘과 다른 item 을 식별했을 때만 구역을 나눈다.
        // - 손쉬운 사용이 없으면 어느 앱의 item 인지 모르고 옮기지도 못한다.
        // - 화면 기록이 없으면 창 이름을 못 읽어 자기 아이콘조차 못 알아보고, 식별 키가 이름 없이 저장된다.
        // 이 상태로 진행하면 잘못된 고정 목록이 저장되고 아이콘이 전부 숨김으로 간다.
        guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), first.ownIcon != nil,
              first.items.contains(where: { $0.role == .normal }) else {
            if !loggedWaiting {
                loggedWaiting = true
                Log.write("setup: 권한(손쉬운 사용=\(AXIsProcessTrusted()) 화면 기록=\(CGPreflightScreenCaptureAccess())) 또는 item 식별을 기다리는 중. 화면 기록은 허용한 뒤 Barback 을 다시 실행해야 적용된다")
            }
            snapshot = first
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.start() }
            return
        }
        snapshot = first
        let store = LayoutStore.shared
        if !store.didSetup {
            store.pinned = Self.defaultPinned(from: first)
            store.didSetup = true
            Log.write("setup: 처음 실행 — 고정 \(store.pinned.count)개: \(store.pinned.joined(separator: ", "))")
        }
        // 구분선이 처음 놓일 자리: 고정한 item 중 가장 왼쪽 것의 바로 왼쪽.
        if LayoutStore.preferredPosition(BarScanner.dividerName) == nil, let maxX = first.displayMaxX {
            let pinnedSet = Set(store.pinned)
            let leftmost = first.items.filter { pinnedSet.contains($0.id) && $0.onScreen }.map { $0.frame.minX }.min()
                ?? first.ownIcon?.frame.minX
            if let leftmost { LayoutStore.setPreferredPosition(maxX + 2 - leftmost, BarScanner.dividerName) }
        }
        LayoutStore.markVisible(BarScanner.dividerName)
        // 구분선은 처음부터 늘린 채로 만든다. 접힌 상태에서는 숨김 구역 item 까지 메뉴바에 몰려
        // 폭이 넘치고, 그 상태에서는 이동 결과가 일정하지 않아 정렬이 같은 이동을 되풀이한다.
        // 저장된 위치 덕분에 고정한 item 은 구분선 오른쪽에 그대로 있다.
        let d = NSStatusBar.system.statusItem(withLength: Self.expandedLength)
        d.autosaveName = BarScanner.dividerName
        d.button?.image = nil
        d.button?.title = ""
        d.button?.isEnabled = false
        divider = d

        ItemIdentity.shared.debug = { Log.write("identity: \($0)") }
        engine.start()
        // 구분선 창이 생기고 배치가 자리 잡을 시간을 준 뒤 정렬한다.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
            sectionsActive = true
            engine.arrangeNow { remaining in
                if remaining > 0 { Log.write("setup: 첫 정렬에서 \(remaining)건이 남음(자동 정렬이 이어서 처리)") }
            }
        }
    }

    /// 처음 실행 때의 고정 목록: 지금 보이는 item 을 그대로 두되, 노치 오른쪽 폭에 들어가는 만큼만.
    private static func defaultPinned(from snap: BarSnapshot) -> [String] {
        let rightBound = snap.firstFixed?.frame.minX ?? .infinity
        var candidates = snap.items.filter { $0.role == .normal && $0.onScreen && $0.frame.minX < rightBound }
        // 배터리는 보이지 않더라도 고정 목록에 넣는다(오른쪽 끝).
        if let battery = snap.items.first(where: { $0.id == "com.apple.controlcenter|Battery" }),
           !candidates.contains(where: { $0.windowID == battery.windowID }) {
            candidates.append(battery)
        }
        guard let limit = BarScanner.notchLimit else { return candidates.map { $0.id } }
        let reserved = snap.items.filter { $0.role == .fixed }.reduce(0) { $0 + $1.frame.width }
            + (snap.ownIcon?.frame.width ?? 32) + 8
        var budget = limit - reserved
        var chosen: [BarItem] = []
        for item in candidates.reversed() {            // 오른쪽 것부터 채운다
            if item.frame.width <= budget { chosen.insert(item, at: 0); budget -= item.frame.width }
        }
        return chosen.map { $0.id }
    }

    /// 안전 확인: 구분선을 늘린 상태에서 Barback 아이콘이 화면에 안 보이면(스냅숏 세 번 연속) 구분선을 접는다.
    /// 아이콘이 안 보이면 패널도 설정도 열 수 없기 때문이다. 20초 뒤 다시 늘려 보고, 세 번까지만 한다.
    private func checkOwnIcon(_ snap: BarSnapshot) {
        guard sectionsActive, !snap.items.isEmpty else { return }
        if let own = snap.ownIcon, own.onScreen { ownHiddenCount = 0; return }
        ownHiddenCount += 1
        guard ownHiddenCount >= 3 else { return }
        ownHiddenCount = 0
        sectionsActive = false
        divider?.length = Self.collapsedLength
        Log.write("safety: Barback 아이콘이 화면에 없어 구분선을 접음(시도 \(reexpandTries + 1)/3)")
        engine.requestArrange()
        guard reexpandTries < 3 else { return }
        reexpandTries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, !self.sectionsActive else { return }
            self.divider?.length = Self.expandedLength
            self.sectionsActive = true
        }
    }

    // MARK: - 아이콘 클릭

    @objc private func iconClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) ?? false) {
            showMenu()
        } else {
            togglePanel()
        }
    }

    private func togglePanel() {
        if panel.isVisible {
            panel.dismiss()
            return
        }
        // 패널이 열린 채 아이콘을 누르면 패널이 먼저 닫힌다. 그 클릭으로 다시 열지 않는다.
        if Date().timeIntervalSince(panel.lastClosed) < 0.25 { return }
        // 가진 배치와 그림으로 바로 띄우고, 새로 읽은 결과는 뒤에서 반영한다.
        panel.present(items: snapshot.panelItems, anchor: statusItem.button)
        engine.refreshNow()
    }

    // MARK: - 메뉴

    private func showMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            return item
        }
        _ = add("숨긴 아이콘 보기", #selector(openPanelFromMenu))
        _ = add("설정…", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        _ = add("지금 정렬", #selector(arrangeNow))
        let auto = add("배치 자동으로 되돌리기", #selector(toggleAuto))
        auto.state = LayoutStore.shared.autoArrange ? .on : .off
        if !AXIsProcessTrusted() {
            menu.addItem(.separator())
            _ = add("손쉬운 사용 권한 허용하기…", #selector(requestAccessibility))
        }
        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(.separator())
            _ = add("화면 기록 권한 허용하기… (허용 뒤 다시 실행)", #selector(requestScreenCapture))
        }
        menu.addItem(.separator())
        _ = add("로그 보기", #selector(openLog))
        _ = add("Barback 종료", #selector(quit), key: "q")
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func openPanelFromMenu() { if !panel.isVisible { panel.present(items: snapshot.panelItems, anchor: statusItem.button); engine.refreshNow() } }
    @objc private func openSettings() { settings.show(snapshot: snapshot); engine.refreshNow() }
    @objc private func toggleAuto() { LayoutStore.shared.autoArrange.toggle(); engine.requestArrange() }
    @objc private func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    @objc private func requestScreenCapture() { _ = CGRequestScreenCaptureAccess() }
    @objc private func openLog() {
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Barback.log"))
    }
    @objc private func arrangeNow() {
        engine.arrangeNow { [weak self] remaining in
            DispatchQueue.main.async {
                self?.settings.setStatus(remaining == 0 ? "정렬했습니다" : "\(remaining)건을 옮기지 못했습니다(로그 참고)")
            }
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

//
//  MenuBarController.swift
//  Barback
//
//  Barback 메인 컨트롤러.
//  메뉴바에 항상 보이는 Barback 아이콘을 두고, 클릭하면 '가려진 것 포함 모든 메뉴바 아이콘'을
//  캡처해 패널로 보여준다. 패널에서 아이콘을 클릭하면:
//    - 보이는 아이템: 그 자리에서 바로 클릭 → 메뉴 열림
//    - 가려진 아이템: 가시영역으로 끌어낸 뒤 클릭 → 메뉴 열림 (다음 패널 열 때 원위치)
//

import Cocoa

@MainActor
final class MenuBarController {
    private let statusItem: NSStatusItem
    private let panel = RevealPanel()
    private let settings = SettingsWindowController()
    private var panelVisible = false

    /// 끌어내서 임시로 보이게 한 아이템들 (다음 패널 열 때 다시 숨김).
    /// (윈도우ID, pid, 끌어내기 전 원래 minX) — 원래 위치로 되돌려 위치 오염을 막는다.
    private var revealedItems: [(CGWindowID, pid_t, CGFloat)] = []

    private static let iconAutosave = "BarbackIcon"

    /// Barback 자기 아이콘의 화면 x좌표 (스캔/재배치에서 위치로 제외하기 위함).
    /// (windowNumber 는 CGWindowID 와 안 맞아 위치 매칭이 신뢰성 높음)
    private var ownMinX: CGFloat? {
        statusItem.button?.window?.frame.minX
    }

    init() {
        // Barback 아이콘은 '무조건' 메뉴바에 보여야 한다.
        // 위치값은 낮을수록 우측(가시 영역, 시스템 클러스터 왼쪽), 높을수록 좌측(넘침 영역).
        // nil 일 때만 세팅하면 한번 557 등으로 드리프트된 뒤 계속 넘침에 숨는다(실측).
        // → 매 실행마다 0(최우측 서드파티 슬롯)으로 강제해 항상 보이게 한다.
        StatusItemDefaults.setPreferredPosition(0, Self.iconAutosave)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = Self.iconAutosave
        configure()

        // 패널이 닫힌 직후, 아직 캐시 없는 오프스크린 아이콘을 자동 프라임(끌어내기→캡처→원위치).
        // 패널이 사라진 뒤 실행돼 깜빡임이 덜 거슬리고, 세션당 항목별 1회만 시도(무한반복 방지).
        // 패널 닫힘 시 자동 prime 비활성화: reveal 드래그가 메뉴바 리플로우로 좌측 앱 메뉴
        // 겹침을 유발하므로 자동 실행하지 않는다. (우클릭 '가려진 아이콘 미리 채우기'로 수동 실행만 가능)
        // panel.onDismiss = {
        //     Task.detached { await MenuBarScanner.primeHiddenIcons() }
        // }
    }

    /// 앱 시작 직후(메뉴바 안정화 후) 1회 자동 프라임 — 첫 패널부터 실제 아이콘이 뜨게 한다.
    func primeSoonAfterLaunch() {
        Task.detached {
            try? await Task.sleep(nanoseconds: 6_000_000_000)   // 6s: 로그인 시 메뉴바 항목 등록 대기
            await MenuBarScanner.primeHiddenIcons()
        }
    }

    private func configure() {
        guard let button = statusItem.button else { return }
        let img = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "Barback")
        img?.isTemplate = true
        button.image = img
        button.target = self
        button.action = #selector(iconClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "Barback — 클릭: 가려진 메뉴바 아이콘 펼치기"
    }

    @objc private func iconClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) ?? false) {
            showMenu()
        } else {
            togglePanel()
        }
    }

    private func togglePanel() {
        if panelVisible {
            panel.dismiss()
            panelVisible = false
            return
        }
        panelVisible = true
        let toHide = revealedItems
        revealedItems.removeAll()

        let exclude = ownMinX
        Task { @MainActor in
            let items = await MenuBarScanner.revertAndScan(toHide, excludingNearX: exclude)
            guard self.panelVisible else { return }   // 그새 닫혔으면 무시
            self.panel.present(items: items, anchorButton: self.statusItem.button) { [weak self] picked in
                self?.handlePick(picked, allItems: items)
            }
        }
    }

    private func handlePick(_ item: MenuBarItem, allItems: [MenuBarItem]) {
        panelVisible = false

        let itemID = item.windowID
        let itemPID = item.ownerPID
        let itemFrame = item.frame

        if !item.isHidden {
            // 보이는 아이템: 직접 클릭
            DispatchQueue.global(qos: .userInitiated).async {
                ClickForwarder.clickAt(point: CGPoint(x: itemFrame.midX, y: itemFrame.midY),
                                       windowID: itemID, pid: itemPID)
            }
            return
        }

        // 가려진 아이템: 명확히 보이는 오른쪽 영역(rightmost 보이는 아이템 왼쪽)으로 끌어낸 뒤 클릭.
        // (leftmost 는 노치/카메라 근처라 거기로 숨는 것처럼 보임)
        guard let anchor = allItems.last(where: { !$0.isHidden }) else {
            DispatchQueue.global(qos: .userInitiated).async {
                ClickForwarder.clickAt(point: CGPoint(x: itemFrame.midX, y: itemFrame.midY),
                                       windowID: itemID, pid: itemPID)
            }
            return
        }
        let dropPoint = CGPoint(x: anchor.frame.minX, y: anchor.frame.midY)
        let anchorID = anchor.windowID
        let anchorPID = anchor.ownerPID

        DispatchQueue.global(qos: .userInitiated).async {
            let newFrame = MenuBarMover.reveal(itemID: itemID, itemPID: itemPID, dropPoint: dropPoint,
                                               dropID: anchorID, dropPID: anchorPID)
            // 끌어내 온스크린이 된 김에 캡처→캐시 (평소 오프스크린이라 '?' 뜨던 항목을 이때 확보).
            if let nf = newFrame {
                Task { await MenuBarScanner.captureAndCache(id: itemID, frame: nf) }
            }
            let pt = newFrame.map { CGPoint(x: $0.midX, y: $0.midY) }
                ?? CGPoint(x: itemFrame.midX, y: itemFrame.midY)
            ClickForwarder.clickAt(point: pt, windowID: itemID, pid: itemPID)
            DispatchQueue.main.async { [weak self] in
                // 끌어내기 전 원래 x(itemFrame.minX)를 함께 저장 → 다음 숨김 때 그 자리로 복원.
                self?.revealedItems.append((itemID, itemPID, itemFrame.minX))
            }
        }
    }

    // MARK: - 우클릭 메뉴

    private func showMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: "Barback", action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: "패널 열기", action: #selector(openPanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "아이콘 순서 설정…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "가려진 아이콘 미리 채우기", action: #selector(primeIcons), keyEquivalent: "").target = self
        menu.addItem(withTitle: "가려진 아이콘 원위치", action: #selector(revertAll), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Barback 종료", action: #selector(quit), keyEquivalent: "q").target = self

        let origin = NSPoint(x: 0, y: button.bounds.height + 4)
        menu.popUp(positioning: nil, at: origin, in: button)
    }

    @objc private func openPanel() { if !panelVisible { togglePanel() } }

    /// 완전 오프스크린이라 '?' 로 뜨던 아이콘들을 잠깐 끌어내 캡처→캐시→원위치.
    /// 드래그가 usleep 로 블록하므로 메인 스레드 밖(detached)에서 실행 → 비컨.
    @objc private func primeIcons() {
        // 수동 실행: 이번 세션 시도 이력을 지워 (실패했던 것 포함) 전부 다시 프라임.
        Task.detached {
            MenuBarScanner.resetPrimeAttempts()
            await MenuBarScanner.primeHiddenIcons()
        }
    }

    @objc private func openSettings() {
        settings.excludeNearX = ownMinX
        settings.show()
    }

    @objc private func revertAll() {
        let toHide = revealedItems
        revealedItems.removeAll()
        guard !toHide.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            for (id, pid, originX) in toHide { MenuBarMover.hide(itemID: id, pid: pid, toX: originX) }
        }
    }

    @objc private func quit() {
        revertAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }
}

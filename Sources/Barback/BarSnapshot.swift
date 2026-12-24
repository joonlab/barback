//
//  BarSnapshot.swift
//  Barback
//
//  어느 한 순간의 메뉴바 배치. 활성 메뉴바 줄(실제 창 줄)의 item 만 담는다.
//  다른 디스플레이에 그려지는 복사본 창은 뺀다(캡처가 비고, 같은 item 이 두 번 나오는 원인이었다).
//

import Cocoa

struct BarItem: Sendable {
    enum Role: Sendable {
        case normal     // 옮기고 고정할 수 있는 item
        case ownIcon    // Barback 아이콘
        case divider    // Barback 구분선(왼쪽이 숨김 구역)
        case fixed      // 시계·제어 센터. macOS 가 자리를 고정한다
        case unknown    // 아직 어느 앱 것인지 모르는 item
    }

    let windowID: CGWindowID
    let frame: CGRect
    let key: ItemKey?
    /// item 을 만든 앱의 pid(모르면 0).
    let pid: pid_t
    /// 창 소유 프로세스 pid. 합성 이벤트는 이쪽으로 보낸다.
    let ownerPID: pid_t
    let appName: String
    let title: String
    let windowName: String
    let onScreen: Bool
    let role: Role

    /// 저장·캐시에 쓰는 문자열. 식별 전이면 창 번호.
    var id: String { key?.description ?? "wid:\(windowID)" }

    var isSystem: Bool { key?.owner == "com.apple.controlcenter" }

    /// macOS 가 자리를 정해 옮길 수 없는 표시(마이크·카메라 사용 표시). 구역 정리 대상에서 뺀다.
    var isSystemPlaced: Bool { isSystem && windowName == "AudioVideoModule" }

    var displayName: String {
        if isSystem { return BarItem.systemNames[windowName] ?? windowName }
        if appName.isEmpty { return "알 수 없는 항목" }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, t != appName { return "\(appName) · \(t)" }
        return appName
    }

    private static let systemNames: [String: String] = [
        "Battery": "배터리", "WiFi": "Wi-Fi", "Sound": "사운드", "ScreenMirroring": "화면 미러링",
        "NowPlaying": "지금 재생 중", "Clock": "시계", "BentoBox-0": "제어 센터", "Bluetooth": "Bluetooth",
        "FocusModes": "집중 모드", "Display": "디스플레이", "AirDrop": "AirDrop", "UserSwitcher": "사용자 전환",
        "KeyboardBrightness": "키보드 밝기", "AudioVideoModule": "마이크·카메라 사용 표시",
        "Hearing": "청각", "AccessibilityShortcuts": "손쉬운 사용 단축키", "StageManager": "스테이지 매니저",
    ]
}

struct BarSnapshot: Sendable {
    /// 왼쪽 → 오른쪽 순서.
    let items: [BarItem]
    /// 활성 메뉴바 줄의 y(화면 좌표).
    let rowY: CGFloat
    /// 보이는 구역에 쓸 수 있는 폭. 노치가 없으면 nil(넉넉함).
    let visibleLimit: CGFloat?
    /// 활성 메뉴바가 있는 화면의 오른쪽 끝 x.
    let displayMaxX: CGFloat?
    /// 시스템 설정 > 메뉴 막대에서 꺼 둔 앱 이름.
    let disallowedApps: [String]

    static let empty = BarSnapshot(items: [], rowY: 0, visibleLimit: nil, displayMaxX: nil, disallowedApps: [])

    var divider: BarItem? { items.first { $0.role == .divider } }
    var ownIcon: BarItem? { items.first { $0.role == .ownIcon } }
    /// 가장 왼쪽의 고정 item(보이는 구역의 오른쪽 경계).
    var firstFixed: BarItem? { items.filter { $0.role == .fixed }.min { $0.frame.minX < $1.frame.minX } }

    /// 구분선과 고정 item 사이에 있는 item(보이는 구역). 구분선이 없으면 화면에 보이는 것.
    var visibleSection: [BarItem] {
        let rightBound = firstFixed?.frame.minX ?? .infinity
        guard let d = divider else {
            return items.filter { $0.role != .fixed && $0.onScreen && $0.frame.minX < rightBound }
        }
        return items.filter {
            $0.role != .fixed && $0.role != .divider && $0.frame.minX >= d.frame.maxX - 0.5 && $0.frame.minX < rightBound
        }
    }

    /// 패널에 보여 줄 item: 보이는 구역 밖이거나, 구역 안이어도 화면에 안 보이는 것.
    var panelItems: [BarItem] {
        let visible = Set(visibleSection.filter { $0.onScreen }.map { $0.windowID })
        return items.filter {
            ($0.role == .normal || $0.role == .unknown) && !visible.contains($0.windowID)
        }
    }

    /// 보이는 구역이 차지하는 폭(고정 item 포함).
    var visibleUsedWidth: CGFloat {
        visibleSection.reduce(0) { $0 + $1.frame.width } + items.filter { $0.role == .fixed }.reduce(0) { $0 + $1.frame.width }
    }

    func item(forID id: String) -> BarItem? { items.first { $0.id == id } }
}

enum BarScanner {
    static let iconName = "BarbackIcon"
    static let dividerName = "BarbackDivider"
    private static let ownBundleID = Bundle.main.bundleIdentifier ?? "com.joonlab.barback"
    /// 화면에 보이려면 item 왼쪽 끝이 노치 오른쪽 경계보다 이만큼 더 오른쪽이어야 한다(실측: 859 는 가려지고 868 은 보임).
    static let notchMargin: CGFloat = 16

    /// 현재 배치를 읽는다. AX 조회가 필요할 수 있으므로 메인 스레드에서 부르지 않는다.
    static func snapshot(forceFullWalk: Bool = false) -> BarSnapshot {
        let identity = ItemIdentity.shared
        identity.selfNames = [iconName, dividerName]
        let all = identity.snapshot(forceFullWalk: forceFullWalk)
        let windows = all.filter { $0.windowID != 0 }
        guard !windows.isEmpty else { return .empty }

        // 실제 창 줄: 시계가 있는 줄. 없으면 식별된 item 이 가장 많은 줄.
        let rows = Dictionary(grouping: windows, by: { $0.frame.minY.rounded() })
        let rowKey = rows.first { $0.value.contains { $0.kind == .active && $0.windowName == "Clock" } }?.key
            ?? rows.max { a, b in
                a.value.filter { $0.kind == .active }.count < b.value.filter { $0.kind == .active }.count
            }?.key
        guard let rowKey, let row = rows[rowKey] else { return .empty }

        var items: [BarItem] = []
        for w in row where w.kind == .active || w.kind == .unknown {
            let role: BarItem.Role
            if w.kind == .unknown || w.key == nil {
                role = .unknown
            } else if w.windowName == iconName && w.key?.owner == ownBundleID {
                role = .ownIcon
            } else if w.windowName == dividerName && w.key?.owner == ownBundleID {
                role = .divider
            } else if w.key?.owner == "com.apple.controlcenter",
                      w.windowName == "Clock" || w.windowName.hasPrefix("BentoBox") {
                role = .fixed
            } else {
                role = .normal
            }
            // 폭이 넓은 미식별 창은 item 이 아니다(다른 앱의 구분선 등).
            if role == .unknown && w.frame.width > 400 { continue }
            items.append(BarItem(windowID: w.windowID, frame: w.frame, key: w.key, pid: w.pid, ownerPID: w.ownerPID,
                                 appName: w.appName, title: w.axTitle, windowName: w.windowName,
                                 onScreen: w.isOnScreen, role: role))
        }
        items.sort { ($0.frame.minX, $0.windowID) < ($1.frame.minX, $1.windowID) }

        let disallowed = all.filter { $0.kind == .disallowed }.map { $0.appName }.sorted()
        let display = activeDisplay(rowY: rowKey, items: items)
        return BarSnapshot(items: items, rowY: rowKey, visibleLimit: display.limit, displayMaxX: display.maxX,
                           disallowedApps: Array(Set(disallowed)).sorted())
    }

    /// 활성 메뉴바가 있는 화면의 오른쪽 끝과, 노치가 있으면 노치 오른쪽 폭.
    private static func activeDisplay(rowY: CGFloat, items: [BarItem]) -> (limit: CGFloat?, maxX: CGFloat?) {
        guard let probe = items.last(where: { $0.role == .fixed }) ?? items.last else { return (nil, nil) }
        for screen in NSScreen.screens {
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let b = CGDisplayBounds(n)
            if abs(b.minY - rowY) < 1, probe.frame.midX >= b.minX, probe.frame.midX <= b.maxX + 2 {
                return (screen.auxiliaryTopRightArea?.width, b.maxX)
            }
        }
        return (nil, nil)
    }

    /// 노치가 있는 화면의 노치 오른쪽 폭(여러 개면 가장 좁은 값). 보이는 구역 용량의 기준.
    static var notchLimit: CGFloat? {
        NSScreen.screens.compactMap { $0.auxiliaryTopRightArea?.width }.min().map { $0 - notchMargin }
    }
}

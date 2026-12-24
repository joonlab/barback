//
//  main.swift
//  Barback — macOS 메뉴바 관리 앱
//

import Cocoa

// 진단용 명령행: 현재 배치와 정렬 계획을 찍고 끝낸다(아무것도 옮기지 않는다).
if CommandLine.arguments.contains("--dump") {
    ItemIdentity.shared.debug = { print("identity: \($0)") }
    let snap = BarScanner.snapshot(forceFullWalk: true)
    print("walk apps=\(ItemIdentity.shared.lastWalkAppCount) \(Int(ItemIdentity.shared.lastWalkMs))ms discarded=\(ItemIdentity.shared.lastRoundsDiscarded)")
    print("rowY=\(snap.rowY) limit=\(snap.visibleLimit.map { "\($0)" } ?? "-") displayMaxX=\(snap.displayMaxX.map { "\($0)" } ?? "-") items=\(snap.items.count) disallowed=\(snap.disallowedApps.count)")
    let visible = Set(snap.visibleSection.map { $0.windowID })
    for item in snap.items {
        print(String(format: "%@ %@ x=%8.1f w=%6.1f on=%d  %@  [%@]",
                     visible.contains(item.windowID) ? "V" : "-", "\(item.role)".padding(toLength: 8, withPad: " ", startingAt: 0),
                     item.frame.minX, item.frame.width, item.onScreen ? 1 : 0, item.displayName, item.id))
    }
    let pinned = LayoutStore.shared.pinned
    print("pinned(\(pinned.count)): \(pinned)")
    for op in LayoutEngine.shared.plan(for: snap, pinned: pinned) { print("plan: \(op)") }
    exit(0)
}

// 실행 중인 Barback 에 명령 보내기(Raycast·스크립트용): --toggle-panel, --settings, --arrange
for (flag, name) in [("--toggle-panel", "togglePanel"), ("--settings", "openSettings"), ("--arrange", "arrangeNow")]
where CommandLine.arguments.contains(flag) {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("com.joonlab.barback." + name), object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // Dock 아이콘 없음, 메뉴바 전용

let delegate = AppDelegate()
app.delegate = delegate

app.run()

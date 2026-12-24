//
//  Activator.swift
//  Barback
//
//  패널에서 고른 item 의 메뉴를 연다.
//  먼저 손쉬운 사용의 누르기 동작(AXPress)을 쓴다. 커서를 건드리지 않는다.
//  누르기가 안 되는 item 은 합성 클릭으로 넘어간다.
//

import Cocoa
import ApplicationServices

enum Activator {
    /// 화면에 보이는 item 을 누른다. 메인 스레드에서 부르지 않는다.
    static func press(_ item: BarItem, right: Bool = false) {
        guard let frame = WindowServer.frame(item.windowID) else { return }
        if right {
            EventSynth.click(windowID: item.windowID, pid: item.ownerPID, right: true)
            return
        }
        let before = Set(WindowServer.onScreenWindows().map { $0.id })
        if item.pid != 0, let element = axElement(pid: item.pid, frame: frame) {
            let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
            if result == .success { return }
            if result == .cannotComplete {
                // 메뉴가 열려 있는 동안 응답이 안 와서 생기는 경우가 많다. 새 창이 떴으면 성공으로 본다.
                for _ in 0..<10 {
                    if WindowServer.onScreenWindows().contains(where: { !before.contains($0.id) && $0.layer > 0 && $0.layer != 25 }) { return }
                    usleep(50_000)
                }
            }
            Log.write("press: AXPress \(result.rawValue) → 합성 클릭 (\(item.id))")
        }
        EventSynth.click(windowID: item.windowID, pid: item.ownerPID)
    }

    /// 앱의 메뉴바 item 요소 가운데 창 프레임과 중심이 맞는 것.
    private static func axElement(pid: pid_t, frame: CGRect) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &children) == .success,
              let kids = children as? [AXUIElement] else { return nil }
        for kid in kids {
            var p: CFTypeRef?, s: CFTypeRef?
            guard AXUIElementCopyAttributeValue(kid, kAXPositionAttribute as CFString, &p) == .success,
                  AXUIElementCopyAttributeValue(kid, kAXSizeAttribute as CFString, &s) == .success,
                  let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { continue }
            var point = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(p as! AXValue, .cgPoint, &point)
            AXValueGetValue(s as! AXValue, .cgSize, &size)
            guard size.width > 0 else { continue }
            if abs(point.x + size.width / 2 - frame.midX) <= 3, abs(point.y + size.height / 2 - frame.midY) <= 8 {
                AXUIElementSetMessagingTimeout(kid, 0.4)
                return kid
            }
        }
        return nil
    }
}

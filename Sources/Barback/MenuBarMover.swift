//
//  MenuBarMover.swift
//  Barback
//
//  노치 뒤/공간 밖에 가려진 메뉴바 아이템을 ⌘-드래그(CGEvent 합성)로
//  가시영역으로 끌어내거나(reveal), 다시 좌측으로 밀어 숨긴다(hide).
//
//  Ice 의 move() 원리: 시작점을 화면 밖(20000,20000)에 두고 windowID 로 아이템을 '집어',
//  목표 좌표에 windowID(드롭 기준)로 '놓는다'. ⌘ 플래그를 켠 채 드래그.
//  ⚠️ 비공개 동작 — 향후 macOS 에서 바뀔 수 있음.
//

import Cocoa

enum MenuBarMover {
    private static let offscreen = CGPoint(x: 20_000, y: 20_000)

    /// 가려진 아이템을 dropPoint(가시영역, anchor 왼쪽)로 끌어낸다. 끌어낸 뒤의 새 프레임을 반환.
    static func reveal(itemID: CGWindowID, itemPID: pid_t, dropPoint: CGPoint,
                       dropID: CGWindowID, dropPID: pid_t) -> CGRect? {
        // dropPoint.x 는 호출부에서 '가장 오른쪽 보이는 아이템'이라 보통 양수지만, 유효 최좌단 미만이면 보정.
        let x = clampLeft(dropPoint.x)
        dragMove(itemID: itemID, itemPID: itemPID, to: CGPoint(x: x, y: dropPoint.y), dropID: dropID, dropPID: dropPID)
        return Bridging.windowFrame(itemID)
    }

    /// 아이템을 원래 있던 x(끌어내기 전 위치)로 되돌려 다시 숨긴다.
    /// ⚠️ 과거엔 무조건 x=2(맨 왼쪽)로 밀었는데, OS 가 그 far-left 위치를 영구 저장해
    ///    오버플로 시 항목이 화면 왼쪽 밖으로 낙하(배터리 실종 버그)했다. 원위치 복원으로 방지.
    static func hide(itemID: CGWindowID, pid: pid_t, toX: CGFloat) {
        // 원위치가 유효 최좌단(848) 이상이면 그대로 복원. 그 미만(음수 보조복사본, 앱 메뉴 영역
        // 0~663, 노치 내부)이면 앱 메뉴 위로 튀지 않게 노치 오른쪽 유효영역 최좌단으로 보낸다.
        let x = clampLeft(toX)
        dragMove(itemID: itemID, itemPID: pid, to: CGPoint(x: x, y: 12), dropID: itemID, dropPID: pid)
    }

    /// 아이템을 rightItem 의 '왼쪽'으로 이동 (순서 재배치용).
    static func move(itemID: CGWindowID, itemPID: pid_t, toLeftOf rightID: CGWindowID, rightPID: pid_t) {
        guard let rf = Bridging.windowFrame(rightID) else { return }
        // 우측 이웃 프레임이 유효 최좌단 미만(보조 복사본·앱 메뉴/노치 영역)이면 앱 메뉴 위로 드롭되지 않게 보정.
        let x = clampLeft(rf.minX)
        dragMove(itemID: itemID, itemPID: itemPID,
                 to: CGPoint(x: x, y: rf.midY), dropID: rightID, dropPID: rightPID)
    }

    // MARK: - 저수준 ⌘-드래그

    private static func dragMove(itemID: CGWindowID, itemPID: pid_t, to endPoint: CGPoint,
                                 dropID: CGWindowID, dropPID: pid_t) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        ClickForwarder.permitAllEvents(source)

        // 집기: 화면 밖에서 itemID 로 mouseDown
        makeMove(.leftMouseDown, at: offscreen, windowID: itemID, pid: itemPID, source: source)?
            .post(tap: .cgSessionEventTap)
        usleep(130_000)
        // 놓기: endPoint 에서 dropID 기준으로 mouseUp
        makeMove(.leftMouseUp, at: endPoint, windowID: dropID, pid: dropPID, source: source)?
            .post(tap: .cgSessionEventTap)
        usleep(180_000)
    }

    private static func makeMove(_ type: CGEventType, at loc: CGPoint, windowID: CGWindowID,
                                 pid: pid_t, source: CGEventSource) -> CGEvent? {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: loc, mouseButton: .left) else {
            return nil
        }
        e.flags = .maskCommand   // ⌘ 누른 채 드래그 = 메뉴바 아이템 이동
        let wid = Int64(windowID)
        e.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        e.setIntegerValueField(.eventSourceUserData, value: 0xBA2BAC)
        e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: wid)
        e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: wid)
        e.setIntegerValueField(ClickForwarder.windowIDField, value: wid)
        return e
    }

    // MARK: - 안전 하한 (앱 메뉴/노치 침범 방지)
    //
    //  CGSGetScreenRectForWindow(CGS, 상단원점)와 NSScreen.auxiliary*Area(AppKit, 하단원점)는
    //  x 축이 완전히 동일하다(둘 다 메인 좌단이 x=0, 세로모니터가 왼쪽이면 둘 다 음수). 차이는 y뿐.
    //  이 블록은 x 만 다루므로 좌표 변환이 불필요하다.

    /// 메뉴바 home(=CGMainDisplayID) 스크린. NSScreen.main 은 '키윈도우 있는 화면'이라
    /// 액세서리(LSUIElement) 앱에선 보조 디스플레이를 가리킬 수 있어 반드시 ID 매칭.
    private static func menuBarScreen() -> NSScreen? {
        let mainID = CGMainDisplayID()
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == mainID
        } ?? NSScreen.main
    }

    /// 노치 없는 화면 폴백(앱 메뉴 폭 보수치).
    private static let noNotchLeftBound: CGFloat = 260

    /// status item 을 놓아도 좌측 앱 메뉴/노치를 안 침범하는 최소 x. (실측 노치 맥: 848)
    private static func leftSafeBound() -> CGFloat {
        if let s = menuBarScreen(), let r = s.auxiliaryTopRightArea { return r.minX }
        return noNotchLeftBound
    }

    /// 어떤 목표 x 든 유효 최좌단(leftSafeBound, 노치 오른쪽 status 영역 시작) 미만이면 그 값으로
    /// 클램프한다. 음수(보조 디스플레이 복사본)·앱 메뉴 영역(0~663)·노치 내부가 전부 여기서 차단된다.
    /// ⚠️ 노치 '뒤'(중앙)로 park 하면 macOS 가 노치를 피해 좌우로 스냅하며 앱 메뉴 쪽으로 튈 수
    ///    있어(실측 x=218~411 겹침 재발), park 는 노치 '오른쪽' 유효영역 최좌단으로 고정한다.
    private static func clampLeft(_ x: CGFloat) -> CGFloat {
        let lo = leftSafeBound()
        return (x.isFinite && x >= lo) ? x : lo
    }
}

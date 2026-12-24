//
//  EventSynth.swift
//  Barback
//
//  메뉴바 item 을 ⌘-드래그 합성으로 옮기고, 클릭을 합성한다.
//  - 옮기기: ⌘ 누른 mouseDown(옮길 창) → mouseUp(기준 창) 을 목적지 좌표에서 보낸다.
//    목적지 좌표는 옮기는 방향에 따라 보정한다(move 안의 설명 참고).
//    창 프레임이 바뀔 때까지 기다리고, 기준 창 옆에 붙었는지 확인한 뒤 안 됐으면 다시 한다.
//  - 사용자가 마우스를 쓰는 중에는 보내지 않는다. 커서가 딸려 갔으면 제자리로 돌린다.
//
//  메인 스레드에서 부르지 않는다(대기가 있다).
//

import Cocoa

enum EventSynth {
    enum Side { case left, right }

    private static let windowIDField = CGEventField(rawValue: 0x33)!
    private static let marker: Int64 = 0xBA2BAC

    private static let source: CGEventSource? = {
        guard let s = CGEventSource(stateID: .hidSystemState) else { return nil }
        let permit: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        s.setLocalEventsFilterDuringSuppressionState(permit, state: .eventSuppressionStateSuppressionInterval)
        s.setLocalEventsFilterDuringSuppressionState(permit, state: .eventSuppressionStateRemoteMouseDrag)
        s.localEventsSuppressionInterval = 0
        return s
    }()

    // MARK: - 사용자 입력 상태

    /// 마우스 버튼·수정 키가 눌려 있지 않고, 마우스가 방금 움직이지 않았는가.
    static func inputIsQuiet() -> Bool {
        let state = CGEventSourceStateID.hidSystemState
        if CGEventSource.buttonState(state, button: .left) || CGEventSource.buttonState(state, button: .right) { return false }
        let mods: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
        if !CGEventSource.flagsState(state).intersection(mods).isEmpty { return false }
        for type in [CGEventType.mouseMoved, .leftMouseDragged, .scrollWheel] {
            if CGEventSource.secondsSinceLastEventType(state, eventType: type) < 0.15 { return false }
        }
        return true
    }

    /// 입력이 멈출 때까지 기다린다. 시간 안에 멈추지 않으면 false.
    static func waitForQuiet(upTo seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if inputIsQuiet() { return true }
            usleep(100_000)
        }
        return inputIsQuiet()
    }

    /// 본문을 실행하는 동안 커서가 딸려 갔으면 끝난 뒤 원래 자리로 돌린다.
    /// 그 사이 사용자가 직접 마우스를 움직였으면 건드리지 않는다.
    static func preservingCursor<T>(_ body: () -> T) -> T {
        let before = CGEvent(source: nil)?.location
        let started = CFAbsoluteTimeGetCurrent()
        let result = body()
        if let before, let after = CGEvent(source: nil)?.location,
           abs(after.x - before.x) > 1 || abs(after.y - before.y) > 1 {
            let elapsed = CFAbsoluteTimeGetCurrent() - started
            let userMoved = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) < elapsed
            // 사용자가 그 사이 조금 움직였더라도, 커서가 멀리 가 있으면 합성 이벤트가 끌고 간 것이므로 돌려놓는다.
            let far = hypot(after.x - before.x, after.y - before.y) > 60
            if !userMoved || far { CGWarpMouseCursorPosition(before) }
        }
        return result
    }

    // MARK: - 옮기기

    /// item 을 target 의 왼쪽 또는 오른쪽 바로 옆으로 옮긴다(한 번 시도). 바로 옆에 붙었으면 true.
    /// false 여도 옮겨졌을 수 있다(사이에 macOS 가 자리를 정하는 표시가 낀 경우 등).
    /// 호출하는 쪽은 배치를 다시 읽어 판단한다.
    @discardableResult
    static func move(_ item: CGWindowID, pid: pid_t, to side: Side, of target: CGWindowID, targetPID: pid_t) -> Bool {
        guard item != target, let source else { return false }
        do {
            guard let f0 = WindowServer.frame(item), let tf = WindowServer.frame(target) else { return false }
            if isAdjacent(f0, side, tf) { return true }

            // 드롭 좌표(실측 규칙): 놓은 점이 들어 있는 item 의 왼쪽에 끼워진다.
            // 메뉴바는 오른쪽 정렬이라, item 을 집는 순간 그 왼쪽에 있던 item 들이 item 폭만큼 오른쪽으로 온다.
            // 그래서 왼쪽으로 옮길 때는 기준 창이 item 폭만큼 밀린 뒤의 좌표를 써야 한다.
            let movingLeft = f0.minX > tf.minX
            let shift = movingLeft ? f0.width : 0
            let end = CGPoint(x: (side == .left ? tf.minX : tf.maxX) + shift + 1, y: tf.midY)
            post(.leftMouseDown, at: end, windowID: item, pid: pid, command: true, source: source)
            usleep(40_000)
            post(.leftMouseUp, at: end, windowID: target, pid: targetPID, command: false, source: source)
            // 집힌 item 의 프레임이 움직일 때까지(최대 0.25초).
            for _ in 0..<50 {
                if let f = WindowServer.frame(item), f.minX != f0.minX { break }
                usleep(5_000)
            }
            // 눌린 채 남지 않도록 한 번 더 놓는다. 그 사이 사용자가 실제로 버튼을 눌렀으면 보내지 않는다.
            if !CGEventSource.buttonState(.hidSystemState, button: .left) {
                post(.leftMouseUp, at: end, windowID: target, pid: targetPID, command: false, source: source)
            }
            // 기준 창 옆에 붙을 때까지(최대 0.3초).
            for _ in 0..<30 {
                usleep(10_000)
                if let f1 = WindowServer.frame(item), let tf1 = WindowServer.frame(target), isAdjacent(f1, side, tf1) {
                    return true
                }
            }
        }
        return false
    }

    private static func isAdjacent(_ item: CGRect, _ side: Side, _ target: CGRect) -> Bool {
        guard abs(item.minY - target.minY) < 1 else { return false }
        return side == .left ? abs(item.maxX - target.minX) < 1.5 : abs(item.minX - target.maxX) < 1.5
    }

    private static func post(_ type: CGEventType, at point: CGPoint, windowID: CGWindowID, pid: pid_t,
                             command: Bool, source: CGEventSource) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
        if command { e.flags = .maskCommand }
        let wid = Int64(windowID)
        e.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: wid)
        e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: wid)
        e.setIntegerValueField(windowIDField, value: wid)
        e.post(tap: .cgSessionEventTap)
    }

    // MARK: - 클릭

    /// 화면에 보이는 item 을 클릭한다. 커서를 item 위로 옮긴다(메뉴가 그 자리에 열린다).
    static func click(windowID: CGWindowID, pid: pid_t, right: Bool = false) {
        guard let source, let f = WindowServer.frame(windowID) else { return }
        let point = CGPoint(x: f.midX, y: f.midY)
        CGWarpMouseCursorPosition(point)
        usleep(60_000)
        let down: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let up: CGEventType = right ? .rightMouseUp : .leftMouseUp
        for (type, state) in [(down, Int64(1)), (up, Int64(1))] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: right ? .right : .left) else { continue }
            let wid = Int64(windowID)
            e.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
            e.setIntegerValueField(.eventSourceUserData, value: marker)
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: wid)
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: wid)
            e.setIntegerValueField(windowIDField, value: wid)
            e.setIntegerValueField(.mouseEventClickState, value: state)
            e.post(tap: .cghidEventTap)
            usleep(50_000)
        }
    }
}

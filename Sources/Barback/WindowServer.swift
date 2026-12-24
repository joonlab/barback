//
//  WindowServer.swift
//  Barback
//
//  WindowServer 비공개 함수 연결.
//  - 메뉴바 item 창 목록: 공개 CGWindowList 의 onScreenOnly 는 화면 밖으로 밀린 item 을 주지 않는다.
//  - 합성 캡처: 창 여러 개를 한 번에 한 장으로 받는다(ScreenCaptureKit 창별 캡처는 창당 130ms 이상).
//
//  비공식 함수라 macOS 판올림 때 바뀔 수 있다. 심볼이 없으면 빈 결과를 돌려준다.
//

import Cocoa

@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32

@_silgen_name("CGSGetWindowCount")
private func CGSGetWindowCount(_ cid: Int32, _ target: Int32, _ outCount: inout Int32) -> CGError

@_silgen_name("CGSGetProcessMenuBarWindowList")
private func CGSGetProcessMenuBarWindowList(
    _ cid: Int32, _ target: Int32, _ count: Int32,
    _ list: UnsafeMutablePointer<CGWindowID>, _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetScreenRectForWindow")
private func CGSGetScreenRectForWindow(_ cid: Int32, _ wid: CGWindowID, _ outRect: inout CGRect) -> CGError

enum WindowServer {
    private static let cid = CGSMainConnectionID()

    struct Info {
        let id: CGWindowID
        let name: String
        let ownerPID: pid_t
        let ownerName: String
        let layer: Int
        let onScreen: Bool
    }

    /// 화면 밖 것까지 포함한 메뉴바 창 번호 전부(모든 디스플레이, 전폭 배경 창 포함).
    static func menuBarWindowIDs() -> [CGWindowID] {
        var total: Int32 = 0
        guard CGSGetWindowCount(cid, 0, &total) == .success, total > 0 else { return [] }
        var list = [CGWindowID](repeating: 0, count: Int(total))
        var real: Int32 = 0
        let result = list.withUnsafeMutableBufferPointer {
            CGSGetProcessMenuBarWindowList(cid, 0, total, $0.baseAddress!, &real)
        }
        guard result == .success else { return [] }
        return Array(list[..<Int(max(0, min(real, total)))])
    }

    /// 창의 화면 좌표 프레임(왼쪽 위 원점). 화면 밖 창도 된다.
    static func frame(_ id: CGWindowID) -> CGRect? {
        var rect = CGRect.zero
        guard CGSGetScreenRectForWindow(cid, id, &rect) == .success else { return nil }
        return rect
    }

    /// 주어진 창들의 이름·소유자·레이어·표시 여부.
    static func info(for ids: Set<CGWindowID>) -> [CGWindowID: Info] {
        var out: [CGWindowID: Info] = [:]
        for entry in (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? [] {
            guard let n = entry[kCGWindowNumber as String] as? Int, ids.contains(CGWindowID(n)) else { continue }
            out[CGWindowID(n)] = Info(
                id: CGWindowID(n),
                name: entry[kCGWindowName as String] as? String ?? "",
                ownerPID: pid_t(entry[kCGWindowOwnerPID as String] as? Int ?? 0),
                ownerName: entry[kCGWindowOwnerName as String] as? String ?? "",
                layer: entry[kCGWindowLayer as String] as? Int ?? 0,
                onScreen: (entry[kCGWindowIsOnscreen as String] as? Bool) ?? false
            )
        }
        return out
    }

    /// 지금 화면에 보이는 창(번호, 소유 pid, 레이어).
    static func onScreenWindows() -> [(id: CGWindowID, pid: pid_t, layer: Int)] {
        ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []).compactMap {
            guard let n = $0[kCGWindowNumber as String] as? Int else { return nil }
            return (CGWindowID(n), pid_t($0[kCGWindowOwnerPID as String] as? Int ?? 0), $0[kCGWindowLayer as String] as? Int ?? 0)
        }
    }

    // MARK: - 합성 캡처

    private typealias CreateFromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?

    /// SkyLight 의 SLWindowListCreateImageFromArray. 없으면 CoreGraphics 의 같은 함수.
    private static let createFromArray: CreateFromArray? = {
        if let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
           let p = dlsym(sky, "SLWindowListCreateImageFromArray") {
            return unsafeBitCast(p, to: CreateFromArray.self)
        }
        if let cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
           let p = dlsym(cg, "CGWindowListCreateImageFromArray") {
            return unsafeBitCast(p, to: CreateFromArray.self)
        }
        return nil
    }()

    /// 창 테두리 효과 제외(1<<0) + 최고 해상도(1<<3).
    private static let captureOptions: UInt32 = (1 << 0) | (1 << 3)

    /// 창들을 한 장으로 합성해 받는다. 범위는 창들의 외접 사각형.
    /// 메인 스레드에서 부르지 않는다(1초 넘게 멈추는 호출이 관측됐다).
    static func compositeImage(of ids: [CGWindowID]) -> CGImage? {
        guard let create = createFromArray, !ids.isEmpty else { return nil }
        var ptrs: [UnsafeRawPointer?] = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &ptrs, ptrs.count, nil) else { return nil }
        return create(.null, array, captureOptions)?.takeRetainedValue()
    }
}

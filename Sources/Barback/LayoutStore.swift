//
//  LayoutStore.swift
//  Barback
//
//  사용자가 정한 배치와 설정. 화면 좌표가 아니라 item 식별 키의 순서 목록으로 저장한다.
//

import Cocoa

final class LayoutStore: @unchecked Sendable {
    static let shared = LayoutStore()
    private let defaults = UserDefaults.standard
    private let lock = NSLock()

    private enum Key {
        static let pinned = "PinnedItemIDs"
        static let didSetup = "DidInitialSetup"
        static let autoArrange = "AutoArrange"
        static let hotkey = "HotkeyEnabled"
    }

    /// 항상 보이게 둘 item 의 식별 문자열. 메뉴바의 왼쪽 → 오른쪽 순서.
    var pinned: [String] {
        get { lock.lock(); defer { lock.unlock() }; return defaults.stringArray(forKey: Key.pinned) ?? [] }
        set { lock.lock(); defaults.set(newValue, forKey: Key.pinned); lock.unlock() }
    }

    var didSetup: Bool {
        get { defaults.bool(forKey: Key.didSetup) }
        set { defaults.set(newValue, forKey: Key.didSetup) }
    }

    /// 배치가 어긋나면 알아서 되돌릴지. 기본 켬.
    var autoArrange: Bool {
        get { defaults.object(forKey: Key.autoArrange) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.autoArrange) }
    }

    /// 전역 단축키(⌥⌘B)로 패널 열기. 기본 끔.
    var hotkeyEnabled: Bool {
        get { defaults.bool(forKey: Key.hotkey) }
        set { defaults.set(newValue, forKey: Key.hotkey) }
    }

    func pin(_ id: String) {
        var p = pinned
        guard !p.contains(id) else { return }
        p.insert(id, at: 0)   // 새로 고정한 것은 보이는 구역의 왼쪽 끝에 둔다
        pinned = p
    }

    func unpin(_ id: String) { pinned = pinned.filter { $0 != id } }

    // MARK: - NSStatusItem 저장값
    //  NSStatusItem 은 autosaveName 별로 위치를 "NSStatusItem Preferred Position <이름>" 에 저장한다.
    //  값은 (메뉴바 오른쪽 끝 + 2) - item 오른쪽 끝. 비공식 규약이라 바뀌면 처음 놓이는 자리만 달라진다.

    static func preferredPosition(_ autosaveName: String) -> CGFloat? {
        UserDefaults.standard.object(forKey: "NSStatusItem Preferred Position \(autosaveName)") as? CGFloat
    }

    static func setPreferredPosition(_ value: CGFloat, _ autosaveName: String) {
        UserDefaults.standard.set(value, forKey: "NSStatusItem Preferred Position \(autosaveName)")
    }

    /// macOS 26 은 이 값이 false 면 item 을 메뉴바에 올리지 않는다.
    static func markVisible(_ autosaveName: String) {
        UserDefaults.standard.set(true, forKey: "NSStatusItem VisibleCC \(autosaveName)")
    }
}

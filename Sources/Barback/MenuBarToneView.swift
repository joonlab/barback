//
//  MenuBarToneView.swift
//  Barback
//
//  캡처된 메뉴바 아이콘의 배경 뷰.
//  캡처 이미지는 시스템 외형을 따라간다(라이트=어두운 글리프, 다크=밝은 글리프).
//  배경도 라이트/다크에 맞춰 메뉴바 톤으로 갱신해야 아이콘이 보인다 —
//  다크 고정이면 라이트 모드에서 검정 위 검정이 된다.
//

import Cocoa

@MainActor
final class MenuBarToneView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = NSColor(calibratedWhite: dark ? 0.12 : 0.96, alpha: 0.98).cgColor
        layer?.borderColor = NSColor(calibratedWhite: dark ? 1 : 0, alpha: 0.12).cgColor
    }
}

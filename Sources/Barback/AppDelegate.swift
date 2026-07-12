//
//  AppDelegate.swift
//  Barback
//

import Cocoa
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 합성 클릭 전달에는 '손쉬운 사용(Accessibility)' 권한이 필요.
        // 권한이 없으면 시스템 설정 안내 다이얼로그를 띄운다.
        // (kAXTrustedCheckOptionPrompt 의 실제 문자열 값 == "AXTrustedCheckOptionPrompt")
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)

        menuBarController = MenuBarController()
        // 자동 prime 비활성화: primeHiddenIcons 의 reveal(⌘-드래그)이 메뉴바를 리플로우시켜
        // 가려진 아이콘이 좌측 앱 메뉴 위로 밀려나오는 겹침을 유발한다(멀티디스플레이+노치+
        // status item 과다 환경에서 재현). 자동 캡처 UX 를 포기하고 겹침을 원천 차단.
        // (우클릭 '가려진 아이콘 미리 채우기'로 사용자가 명시 실행하는 경로만 남긴다.)
        // menuBarController?.primeSoonAfterLaunch()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}

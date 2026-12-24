//
//  AppDelegate.swift
//  Barback
//

import Cocoa
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AppController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // item 을 옮기고 메뉴를 열려면 손쉬운 사용 권한이 필요하다. 없으면 시스템 안내가 뜬다.
        let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        Log.write("launch: v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") 손쉬운 사용=\(trusted) 화면 기록=\(CGPreflightScreenCaptureAccess())")
        // 화면 기록 권한이 없으면 창 이름을 읽지 못한다. 없으면 시스템 안내를 띄운다.
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        let c = AppController()
        controller = c
        c.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Log.write("quit")
        Log.flush()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

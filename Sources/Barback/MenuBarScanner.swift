//
//  MenuBarScanner.swift
//  Barback
//
//  메뉴바 status item 들을 열거(가려진 것 포함)하고 각 아이콘을 캡처한다.
//  - 열거: Bridging.menuBarWindowIDs (CGS, 숨김 포함)
//  - 가시여부: CGWindowList(.optionOnScreenOnly) 와 대조
//  - 아이콘: ScreenCaptureKit (가려진 윈도우도 캡처 가능)
//

import Cocoa
import ScreenCaptureKit

enum MenuBarScanner {
    private static let statusItemLayer = 25
    private static let controlCenterFallbackPID: pid_t = 0

    // MARK: - 아이콘 캐시
    //  완전히 화면 밖(음수 x)으로 밀린 status item 은 어느 디스플레이에도 합성되지 않아
    //  ScreenCaptureKit 이 픽셀을 못 얻는다(캡처 nil) → 익명(bundleID 없음) 항목은 폴백도
    //  불가 → '?' placeholder 가 떴다. 온스크린일 때(또는 끌어냈을 때) 캡처한 아이콘을
    //  windowID 로 캐시해, 이후 그 항목이 가려져 캡처 불가여도 '기억한 실제 아이콘'을 보여준다.
    //  (windowID 는 ControlCenter 세션 내에서 안정적. CC 재시작 시에만 무효화되고 재수집된다.)
    private static let cacheLock = NSLock()
    // NSLock 으로 직접 동기화하므로 안전 (Swift 6 strict concurrency 에 명시).
    nonisolated(unsafe) private static var iconCache: [CGWindowID: NSImage] = [:]
    // 자동 프라임을 시도한 오프스크린 항목(성공/실패 무관). 세션당 1회로 제한해
    // 캡처가 안 되는 항목에서 무한 깜빡임(끌어내기 반복)을 막는다. (CC 재시작 시 windowID 갱신→재시도)
    nonisolated(unsafe) private static var attemptedPrime: Set<CGWindowID> = []

    static func cachedIcon(for id: CGWindowID) -> NSImage? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return iconCache[id]
    }
    private static func markAttempted(_ id: CGWindowID) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        attemptedPrime.insert(id)
    }
    private static func wasAttempted(_ id: CGWindowID) -> Bool {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return attemptedPrime.contains(id)
    }
    private static func storeIcon(_ image: NSImage, for id: CGWindowID) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        iconCache[id] = image
        // 세션 churn 방어: 지나치게 커지면 절반 비운다 (아이콘은 작아 실사용상 도달 드묾).
        if iconCache.count > 400 {
            for k in iconCache.keys.prefix(200) { iconCache.removeValue(forKey: k) }
        }
    }

    /// 이전에 끌어낸 아이템들을 먼저 원위치(숨김)한 뒤 스캔. (패널 열 때 호출)
    /// - toHide: (윈도우ID, pid, 끌어내기 전 원래 minX). 원래 x 로 되돌려 위치 오염을 막는다.
    static func revertAndScan(_ toHide: [(CGWindowID, pid_t, CGFloat)], excludingNearX: CGFloat? = nil) async -> [MenuBarItem] {
        for (id, pid, originX) in toHide {
            MenuBarMover.hide(itemID: id, pid: pid, toX: originX)
        }
        return await scan(excludingNearX: excludingNearX)
    }

    /// 현재 메뉴바 아이템들을 좌→우 순서로 반환 (가려진 것 포함, 아이콘 캡처 포함).
    /// - Parameter excludingNearX: 이 x좌표 부근(±8pt)의 아이템 제외 (Barback 자기 아이콘).
    ///   windowNumber 는 64비트 내부값이라 CGWindowID 와 안 맞으므로 위치로 식별한다.
    static func scan(excludingNearX: CGFloat? = nil) async -> [MenuBarItem] {
        let ids = Bridging.menuBarWindowIDs()
        guard !ids.isEmpty else { return [] }

        // 메타데이터 (소유 pid / 이름 / 레이어) — 필터 없는 전체 윈도우 목록.
        let all = (CGWindowListCopyWindowInfo([], kCGNullWindowID) as? [[String: Any]]) ?? []
        var meta: [CGWindowID: (pid: pid_t, name: String, owner: String)] = [:]
        for info in all {
            guard let n = info[kCGWindowNumber as String] as? Int else { continue }
            let pid = pid_t(info[kCGWindowOwnerPID as String] as? Int ?? 0)
            let name = info[kCGWindowName as String] as? String ?? ""
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            meta[CGWindowID(n)] = (pid, name, owner)
        }

        // 현재 화면에 보이는 status item 집합.
        let onScreen = Set(((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [])
            .filter { ($0[kCGWindowLayer as String] as? Int) == statusItemLayer }
            .compactMap { $0[kCGWindowNumber as String] as? Int }
            .map { CGWindowID($0) })

        // 후보 추리기: 실제 status item 만 (전폭 Menubar 윈도우/Window Server 제외).
        struct Candidate { let id: CGWindowID; let frame: CGRect; let pid: pid_t; let name: String; let hidden: Bool }
        var candidates: [Candidate] = []
        for id in ids {
            guard let f = Bridging.windowFrame(id), f.width > 5, f.width < 300, f.height < 60 else { continue }
            if let ex = excludingNearX, abs(f.minX - ex) < 8 { continue }   // Barback 자기 아이콘 제외(위치)
            let m = meta[id]
            if m?.owner == "Window Server" || m?.name == "Menubar" { continue }
            // Barback 자기 아이콘 제외: 위치(excludingNearX)에 더해 이름으로도 확실히 방어.
            // (메인 디스플레이 copy 의 name 은 bundleID, 보조 copy 는 autosave 라벨 'BarbackIcon')
            if m?.owner == "Barback" || m?.name == "com.joonlab.barback" || m?.name == "BarbackIcon" { continue }
            let pid = m?.pid ?? controlCenterFallbackPID
            candidates.append(Candidate(id: id, frame: f, pid: pid, name: m?.name ?? "", hidden: !onScreen.contains(id)))
        }
        candidates.sort { $0.frame.minX < $1.frame.minX }

        // 멀티 디스플레이 중복 제거: macOS 는 디스플레이마다 메뉴바를 띄워 같은 아이템이
        // 디스플레이 수만큼(각각 다른 x좌표로) 잡힌다. 디스플레이가 둘 이상일 때만
        // 메인 디스플레이 범위의 아이템만 남겨 한 세트로 만든다. (패널도 메인 디스플레이에 뜬다)
        //
        // ⚠️ 단일 디스플레이에서는 이 필터를 적용하지 않는다.
        //    아이템이 너무 많아 메뉴바를 넘치면(overflow) 왼쪽 화면 밖(음수 x)으로 밀려나는데,
        //    그 midX 는 mainBounds.minX 보다 작아 이 필터에 걸려 사라진다. 그러면 정작
        //    '가장 많이 가려진' 아이템(배터리 등)이 패널에서도 빠져 '아예 안 보이는' 버그가 된다.
        //    단일 디스플레이면 중복 자체가 없으므로 전량 유지해 오프엣지 아이템까지 노출한다.
        if NSScreen.screens.count > 1 {
            let mainBounds = CGDisplayBounds(CGMainDisplayID())
            candidates = candidates.filter {
                $0.frame.midX >= mainBounds.minX - 2 && $0.frame.midX <= mainBounds.maxX + 2
            }
        }
        // 안전망: 동일 번들ID 중복도 제거
        var seenBundleID = Set<String>()
        candidates = candidates.filter { c in
            guard c.name.contains(".") else { return true }
            return seenBundleID.insert(c.name).inserted
        }

        // 아이콘 캡처 (ScreenCaptureKit, 동시). blank(투명) 결과는 제외돼 nil 로 온다.
        let images = await captureIcons(for: candidates.map { ($0.id, $0.frame) })

        let runningApps = NSWorkspace.shared.runningApplications
        return candidates.map { c in
            // 이름이 번들ID 형태면(멀티 디스플레이) 앱 이름 보강.
            let bundleID = c.name.contains(".") ? c.name : ""
            let appName: String
            if !bundleID.isEmpty {
                appName = runningApps.first { $0.bundleIdentifier == bundleID }?.localizedName ?? bundleID
            } else {
                appName = ""
            }
            // 아이콘 우선순위: ①이번 캡처 → ②캐시(예전 캡처, 오프스크린 대비) → ③bundleID 앱아이콘.
            // 완전 오프스크린 익명 항목은 ①③ 모두 실패하므로 ②캐시가 '?' 재발을 막는 핵심.
            let icon = images[c.id]
                ?? Self.cachedIcon(for: c.id)
                ?? (bundleID.isEmpty ? nil : Self.appIcon(forBundleID: bundleID))
            return MenuBarItem(
                id: c.id, frame: c.frame, ownerPID: c.pid, isHidden: c.hidden,
                image: icon, displayName: appName, bundleID: bundleID
            )
        }
    }

    /// bundleID 로 실행 중인 앱(또는 설치된 앱)의 아이콘을 가져온다 (캡처 실패 폴백).
    private static func appIcon(forBundleID bundleID: String) -> NSImage? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let icon = app.icon {
            return icon
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }

    // MARK: - ScreenCaptureKit 캡처

    private static func captureIcons(for items: [(CGWindowID, CGRect)]) async -> [CGWindowID: NSImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
            return [:]
        }
        let scByID = Dictionary(content.windows.map { (CGWindowID($0.windowID), $0) }, uniquingKeysWith: { a, _ in a })

        var result: [CGWindowID: NSImage] = [:]
        for (id, frame) in items {
            guard let scWin = scByID[id] else { continue }
            let cfg = SCStreamConfiguration()
            cfg.width = max(2, Int(frame.width * 2))
            cfg.height = max(2, Int(frame.height * 2))
            cfg.showsCursor = false
            let filter = SCContentFilter(desktopIndependentWindow: scWin)
            if let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg),
               !isBlank(cg) {
                let img = NSImage(cgImage: cg, size: NSSize(width: frame.width, height: frame.height))
                result[id] = img
                storeIcon(img, for: id)   // 성공 캡처는 캐시에 저장 → 나중에 가려져도 재사용
            }
        }
        return result
    }

    /// 완전 오프스크린이라 캡처 못 하는(그래서 '?' 로 뜨는) 항목들을 잠깐 끌어내 캡처→캐시→원위치 복원.
    /// 사용자가 우클릭 메뉴로 명시 호출. 짧은 깜빡임 1회로 이후 실제 아이콘을 영구 확보한다.
    /// ⚠️ 메인 스레드에서 호출 금지 (내부 드래그가 usleep 로 블록). Task.detached 등에서 호출.
    @discardableResult
    static func primeHiddenIcons() async -> Int {
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let ids = Bridging.menuBarWindowIDs()
        guard !ids.isEmpty else { return 0 }

        let all = (CGWindowListCopyWindowInfo([], kCGNullWindowID) as? [[String: Any]]) ?? []
        var pidByID: [CGWindowID: pid_t] = [:]
        var nameByID: [CGWindowID: String] = [:]
        for info in all {
            guard let n = info[kCGWindowNumber as String] as? Int else { continue }
            pidByID[CGWindowID(n)] = pid_t(info[kCGWindowOwnerPID as String] as? Int ?? 0)
            nameByID[CGWindowID(n)] = info[kCGWindowName as String] as? String ?? ""
        }
        let onScreen = Set(((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [])
            .filter { ($0[kCGWindowLayer as String] as? Int) == statusItemLayer }
            .compactMap { $0[kCGWindowNumber as String] as? Int }.map { CGWindowID($0) })

        struct It { let id: CGWindowID; let frame: CGRect; let pid: pid_t }
        var items: [It] = []
        for id in ids {
            guard let f = Bridging.windowFrame(id), f.width > 5, f.width < 300, f.height < 60 else { continue }
            let nm = nameByID[id] ?? ""
            if nm == "Menubar" || nm == "com.joonlab.barback" || nm == "BarbackIcon" { continue }
            items.append(It(id: id, frame: f, pid: pidByID[id] ?? controlCenterFallbackPID))
        }
        // 가시 앵커 = 가장 오른쪽 온스크린 항목 (끌어낼 드롭 지점).
        guard let anchor = items.filter({ onScreen.contains($0.id) }).max(by: { $0.frame.minX < $1.frame.minX }) else { return 0 }
        // 완전 오프스크린(오른쪽 끝도 화면 밖) + 아직 캐시 없음 + 이번 세션 미시도 인 것만 대상.
        let targets = items.filter {
            $0.frame.maxX <= mainBounds.minX + 1 && cachedIcon(for: $0.id) == nil && !wasAttempted($0.id)
        }
        guard !targets.isEmpty else { return 0 }

        var primed = 0
        for t in targets {
            markAttempted(t.id)   // 성공/실패 무관 1회 표시 (무한 깜빡임 방지)
            let dropPoint = CGPoint(x: anchor.frame.minX, y: anchor.frame.midY)
            if let nf = MenuBarMover.reveal(itemID: t.id, itemPID: t.pid, dropPoint: dropPoint,
                                            dropID: anchor.id, dropPID: anchor.pid) {
                await captureAndCache(id: t.id, frame: nf)
                if cachedIcon(for: t.id) != nil { primed += 1 }
            }
            MenuBarMover.hide(itemID: t.id, pid: t.pid, toX: t.frame.minX)   // 원래 오프스크린 위치로 복원
        }
        return primed
    }

    /// 수동 "미리 채우기" 용: 시도 이력을 지워 전부 다시 프라임할 수 있게 한다.
    static func resetPrimeAttempts() {
        cacheLock.lock(); defer { cacheLock.unlock() }
        attemptedPrime.removeAll()
    }

    /// 특정 윈도우를 지금 즉시 캡처해 캐시에 저장한다. (가려진 항목을 끌어내 잠깐 보이게 한 직후 호출)
    /// 평소 오프스크린이라 캡처 못 하던 아이콘도, 끌어낸 순간엔 온스크린이라 캡처되어 캐시된다
    /// → 다음 패널부터 '?' 대신 실제 아이콘이 뜬다.
    static func captureAndCache(id: CGWindowID, frame: CGRect) async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let scWin = content.windows.first(where: { CGWindowID($0.windowID) == id }) else { return }
        let cfg = SCStreamConfiguration()
        cfg.width = max(2, Int(frame.width * 2))
        cfg.height = max(2, Int(frame.height * 2))
        cfg.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: scWin)
        if let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg),
           !isBlank(cg) {
            storeIcon(NSImage(cgImage: cg, size: NSSize(width: frame.width, height: frame.height)), for: id)
        }
    }

    /// 캡처 이미지가 사실상 비었는지(거의 투명) 판정. SCK 가 일부 앱의 status item 을
    /// 투명으로 반환하므로, 평균 알파가 낮으면 blank 로 보고 앱 아이콘 폴백을 유도한다.
    /// (실측: 정상 아이콘 avgAlpha ≥ 7, blank 는 정확히 0.0)
    private static func isBlank(_ cg: CGImage) -> Bool {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return true }
        let bpr = w * 4
        var buf = [UInt8](repeating: 0, count: bpr * h)
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: bpr, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var alphaSum = 0.0
        let pixelCount = w * h
        var i = 3
        while i < buf.count { alphaSum += Double(buf[i]); i += 4 }
        return alphaSum / Double(pixelCount) < 5.0
    }
}

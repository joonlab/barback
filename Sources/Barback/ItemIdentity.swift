//
//  ItemIdentity.swift
//  Barback
//
//  macOS 26 에서 status item 창은 전부 Control Center 소유라 창만 봐서는 어느 앱 것인지 알 수 없다.
//  각 앱의 AXExtrasMenuBar 자식 프레임과 창 프레임의 중심을 맞춰 원래 앱을 찾고, 창 번호별로 기억한다.
//  여기서는 읽기만 한다(이벤트 주입·이동 없음).
//

import Cocoa
import ApplicationServices

/// 앱을 다시 띄워도 유지되는 item 식별 키.
struct ItemKey: Hashable, Codable, Sendable, CustomStringConvertible {
    /// 번들 ID. 번들 ID 가 없으면 "adhoc:<스크립트 또는 실행 파일 경로>".
    let owner: String
    /// 활성 메뉴바 쪽 창 이름(= NSStatusItem autosaveName. 지정 안 한 앱은 "Item-0", "Item-1" …).
    /// 그 앱 defaults 의 "NSStatusItem Preferred Position <name>" 키와 같은 문자열이다.
    let name: String
    /// 같은 (owner, name) 이 둘 이상일 때 왼쪽부터 순번.
    let index: Int
    var description: String { index == 0 ? "\(owner)|\(name)" : "\(owner)|\(name)|\(index)" }
}

struct IdentifiedItem: Sendable {
    enum Kind: Sendable { case active      // 활성 메뉴바 디스플레이의 창 (AX 프레임과 대응됨)
                          case mirror      // 비활성 디스플레이의 복사본 창 (이름이 번들 ID)
                          case disallowed  // 시스템 설정 > 메뉴 막대에서 꺼진 앱. 창이 없다
                          case unknown }   // 아직 식별 못 함
    let windowID: CGWindowID      // disallowed 는 0
    let windowName: String        // 창 이름(활성 세트는 autosaveName)
    let ownerPID: pid_t           // 창 소유 프로세스(macOS 26 에서는 Control Center). 합성 이벤트의 대상
    let frame: CGRect
    let kind: Kind
    let key: ItemKey?
    let pid: pid_t                // 원래 앱 pid (모르면 0)
    let appName: String
    let axTitle: String           // 표시용. 계속 바뀌므로 키에 쓰지 않는다
    let isOnScreen: Bool
}

final class ItemIdentity: @unchecked Sendable {
    static let shared = ItemIdentity()

    struct RawWindow { let id: CGWindowID; let frame: CGRect; let name: String; let ownerPID: pid_t; let onScreen: Bool }
    private struct AXEntry { let pid: pid_t; let frame: CGRect; let title: String; let axID: String }
    private struct Resolved { let pid: pid_t; let key: ItemKey; let appName: String; var axTitle: String }

    private let lock = NSLock()
    private var byWindow: [CGWindowID: Resolved] = [:]          // 활성 세트 창 → 식별 결과
    private var noBarUntil: [pid_t: Date] = [:]                 // AXExtrasMenuBar 없는 앱은 한동안 건너뜀
    private var slowUntil: [pid_t: Date] = [:]                  // 타임아웃 난 앱은 잠시 건너뜀
    private var barPIDs: Set<pid_t> = []                        // 지난번에 item 이 있던 앱
    /// Barback 자신의 item 창 이름(autosaveName). AX 로 자기 자신을 조회하지 않고 이름으로 바로 식별한다.
    var selfNames: Set<String> = []
    private let selfPID = getpid()
    private let selfBundleID = Bundle.main.bundleIdentifier ?? "com.joonlab.barback"

    var debug: (@Sendable (String) -> Void)?
    var axMessagingTimeout: Float = 0.25
    var noBarRecheck: TimeInterval = 120
    var slowCooldown: TimeInterval = 10
    private(set) var lastWalkAppCount = 0
    private(set) var lastWalkMs = 0.0

    // MARK: 창 목록

    func rawWindows() -> [RawWindow] {
        let ids = Set(WindowServer.menuBarWindowIDs())
        guard !ids.isEmpty else { return [] }
        var out: [RawWindow] = []
        for (id, info) in WindowServer.info(for: ids) {
            if info.ownerName == "Window Server" { continue }   // 전폭 Menubar 배경
            guard let r = WindowServer.frame(id), r.width > 1 else { continue }
            out.append(RawWindow(id: id, frame: r, name: info.name, ownerPID: info.ownerPID, onScreen: info.onScreen))
        }
        return out.sorted { ($0.frame.minX, $0.id) < ($1.frame.minX, $1.id) }
    }

    /// 창 목록과 프레임만으로 만든 값. 바뀌었을 때만 snapshot 을 다시 부르면 된다(실측 중앙값 4ms).
    func layoutSignature() -> Int {
        var h = Hasher()
        for id in WindowServer.menuBarWindowIDs() {
            let r = WindowServer.frame(id) ?? .zero
            h.combine(id); h.combine(r.minX); h.combine(r.minY); h.combine(r.width)
        }
        return h.finalize()
    }

    // MARK: AX

    private func readExtras(pid: pid_t) -> (AXError, [AXEntry]) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axMessagingTimeout)
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &v)
        guard e == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return (e, []) }
        var ch: CFTypeRef?
        let e2 = AXUIElementCopyAttributeValue(v as! AXUIElement, kAXChildrenAttribute as CFString, &ch)
        guard e2 == .success, let kids = ch as? [AXUIElement] else { return (e2, []) }
        let attrs = [kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute, "AXIdentifier"] as CFArray
        var out: [AXEntry] = []
        for k in kids {
            var vals: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(k, attrs, [], &vals) == .success, let a = vals as? [Any], a.count == 4 else { continue }
            var pt = CGPoint.zero, sz = CGSize.zero
            guard CFGetTypeID(a[0] as CFTypeRef) == AXValueGetTypeID(), CFGetTypeID(a[1] as CFTypeRef) == AXValueGetTypeID() else { continue }
            AXValueGetValue(a[0] as! AXValue, .cgPoint, &pt); AXValueGetValue(a[1] as! AXValue, .cgSize, &sz)
            guard sz.width > 0 else { continue }   // Control Center 는 크기 0 자식이 33개 있다
            out.append(AXEntry(pid: pid, frame: CGRect(origin: pt, size: sz), title: a[2] as? String ?? "", axID: a[3] as? String ?? ""))
        }
        return (.success, out)
    }

    private final class WalkState: @unchecked Sendable {
        let lock = NSLock()
        var entries: [AXEntry] = []; var started = Set<pid_t>(); var done = Set<pid_t>()
        var noBar: [pid_t] = []; var timedOut: [pid_t] = []; var has = Set<pid_t>()
    }

    /// 여러 앱을 동시에(16) 조회한다. deadline 안에 답하지 않은 앱은 기다리지 않고 slowCooldown 동안 건너뛴다.
    private func walk(_ pids: [pid_t], deadline: TimeInterval) -> [AXEntry] {
        let t0 = CFAbsoluteTimeGetCurrent()
        let group = DispatchGroup(); let st = WalkState()
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 16
        let timeout = Double(axMessagingTimeout)
        for pid in pids {
            group.enter()
            queue.addOperation { [self] in
                st.lock.lock(); st.started.insert(pid); st.lock.unlock()
                let s = CFAbsoluteTimeGetCurrent()
                let (err, items) = readExtras(pid: pid)
                let el = CFAbsoluteTimeGetCurrent() - s
                st.lock.lock()
                st.done.insert(pid); st.entries += items
                if err == .success { st.has.insert(pid) }
                else if err == .noValue || err == .attributeUnsupported || (err == .cannotComplete && el < 0.05) || err == .apiDisabled || err == .notImplemented { st.noBar.append(pid) }
                else if err == .cannotComplete && el >= timeout * 0.9 { st.timedOut.append(pid) }
                st.lock.unlock(); group.leave()
            }
        }
        _ = group.wait(timeout: .now() + deadline)
        queue.cancelAllOperations()      // 아직 시작 못 한 앱은 다음 회차에 다시 본다
        st.lock.lock()
        let result = st.entries; let finished = st.done; let begun = st.started; let nb = st.noBar; let to = st.timedOut; let hs = st.has
        st.lock.unlock()
        let now = Date()
        lock.lock()
        for p in nb { noBarUntil[p] = now.addingTimeInterval(noBarRecheck) }
        for p in to where !barPIDs.contains(p) { slowUntil[p] = now.addingTimeInterval(60) }   // 답 없는 보조 프로세스(WebContent 등)
        for p in begun where !finished.contains(p) { slowUntil[p] = now.addingTimeInterval(slowCooldown) }
        barPIDs.formUnion(hs)
        lastWalkAppCount = pids.count; lastWalkMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        lock.unlock()
        return result
    }

    // MARK: 키

    /// 번들 ID 가 없는 프로세스(python3 스크립트 등)의 소유자 문자열.
    static func owner(for pid: pid_t) -> (owner: String, appName: String) {
        let app = NSRunningApplication(processIdentifier: pid)
        if let b = app?.bundleIdentifier { return (b, app?.localizedName ?? b) }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]; var size = 0
        sysctl(&mib, 3, nil, &size, nil, 0)
        var buf = [UInt8](repeating: 0, count: size)
        var args: [String] = []
        if size > 4, sysctl(&mib, 3, &buf, &size, nil, 0) == 0 {
            let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
            args = buf[4..<size].split(separator: 0, omittingEmptySubsequences: true).prefix(argc + 1).map { String(decoding: $0, as: UTF8.self) }
        }
        // args[0]=실행 경로, args[1]=argv0, args[2...]=인자. 인터프리터면 첫 번째 파일 인자를 쓴다.
        let exec = args.first ?? app?.executableURL?.path ?? "pid"
        let script = args.dropFirst(2).first { !$0.hasPrefix("-") && $0.hasPrefix("/") }
        let path = script ?? exec
        return ("adhoc:" + path, (path as NSString).lastPathComponent)
    }

    // MARK: 스냅숏

    private var lastUnresolved: Set<CGWindowID> = []
    private var walkBackoff = 0
    private var nextWalk = Date.distantPast
    private var mirrorIDs: Set<CGWindowID> = []      // AX 와 대응되지 않는다고 확인된 창(비활성 디스플레이 복사본)
    private var disallowedCache: [AXEntry] = []
    private(set) var lastRoundsDiscarded = 0

    private func menuBarBands() -> [CGRect] {
        NSScreen.screens.map { s -> CGRect in
            let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
            let b = CGDisplayBounds(id); return CGRect(x: -100000, y: b.minY, width: 200000, height: 50) }
    }

    /// AX 한 차례 조회 → 창과 대응. 조회 전후로 배치가 같고, 메뉴바 높이에 있는 AX 항목이
    /// 하나도 남지 않을 때만(= 어긋난 값이 섞이지 않았을 때만) 결과를 돌려준다.
    private func coherentRound(_ pids: [pid_t]) -> (windows: [RawWindow], matched: [CGWindowID: AXEntry], disallowed: [AXEntry])? {
        let sig0 = layoutSignature()
        let all = walk(pids, deadline: pids.count <= 64 ? 0.6 : 1.5)
        let windows = rawWindows()
        guard layoutSignature() == sig0 else { debug?("배치가 조회 중 바뀜"); return nil }
        let bands = menuBarBands()
        let onBar = all.filter { e in bands.contains { $0.contains(CGPoint(x: e.frame.midX, y: e.frame.midY)) } }
        let off = all.filter { e in !bands.contains { $0.contains(CGPoint(x: e.frame.midX, y: e.frame.midY)) } }
        var matched: [CGWindowID: AXEntry] = [:]; var used = Set<Int>()
        for w in windows {
            // 대응 규칙: 중심 x 차이 1.5pt 이하(창 안에 들어 있으면 6pt), 중심 y 차이 6pt 이하, 창 폭 - AX 폭이 -3…+24pt.
            var best: (Int, CGFloat)?
            for (i, e) in onBar.enumerated() where !used.contains(i) {
                let dx = abs(e.frame.midX - w.frame.midX), dw = w.frame.width - e.frame.width
                // 보통은 중심이 거의 같다. 시계처럼 글자 폭이 바뀌는 item 은 중심이 몇 pt 어긋나므로,
                // AX 프레임이 창 안에 들어 있으면 6pt 까지 받는다(같은 줄의 창은 서로 겹치지 않는다).
                let contained = e.frame.minX >= w.frame.minX - 2 && e.frame.maxX <= w.frame.maxX + 2
                let close = dx <= 1.5 || (contained && dx <= 6)
                if close, abs(e.frame.midY - w.frame.midY) <= 6, dw >= -3, dw <= 24, dx < (best?.1 ?? .infinity) { best = (i, dx) }
            }
            if let best { used.insert(best.0); matched[w.id] = onBar[best.0] }
        }
        guard used.count == onBar.count else { debug?("대응 안 된 AX " + onBar.enumerated().filter { !used.contains($0.offset) }.map { "pid\($0.element.pid)@\(Int($0.element.frame.minX)),\(Int($0.element.frame.minY)) w\(Int($0.element.frame.width))" }.joined(separator: " ")); return nil }
        return (windows, matched, off)
    }

    /// 현재 메뉴바 item 전부. forceFullWalk=false 면 캐시에 없는 창이 있을 때만 AX 를 부른다.
    func snapshot(forceFullWalk: Bool = false) -> [IdentifiedItem] {
        var windows = rawWindows()
        let alive = Set(windows.map { $0.id })
        lock.lock()
        byWindow = byWindow.filter { alive.contains($0.key) }
        mirrorIDs.formIntersection(alive)
        for w in windows where selfNames.contains(w.name) && byWindow[w.id] == nil {
            byWindow[w.id] = Resolved(pid: selfPID, key: ItemKey(owner: selfBundleID, name: w.name, index: 0), appName: "Barback", axTitle: "")
        }
        let now = Date()
        let mirrorLike: (RawWindow) -> Bool = { $0.name.isEmpty || ($0.name.contains(".") && !$0.name.contains(":")) || Int($0.name) != nil }
        // 식별 안 된 창이 있으면 다시 조회하되, 계속 실패하면 간격을 늘린다(2초 → 최대 30초).
        let unresolved = Set(windows.filter { byWindow[$0.id] == nil && !mirrorIDs.contains($0.id) }.map { $0.id })
        if unresolved != lastUnresolved { lastUnresolved = unresolved; walkBackoff = 0; nextWalk = .distantPast }
        var needs = forceFullWalk || (!unresolved.isEmpty && now >= nextWalk)
        let walked = needs
        let knownBars = barPIDs; let nb = noBarUntil; let sl = slowUntil
        lock.unlock()

        if needs {
            let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.processIdentifier != selfPID }.map { $0.processIdentifier }
            // 1차: item 이 있던 앱만. 2차: 남은 창이 있으면 나머지 앱(없다고 확인된 앱·느린 앱 제외).
            let first = running.filter { knownBars.contains($0) && (sl[$0] ?? .distantPast) < now }
            let second = running.filter { !knownBars.contains($0) && (nb[$0] ?? .distantPast) < now && (sl[$0] ?? .distantPast) < now }
            var discarded = 0
            for (round, pids) in [first, second].enumerated() where !pids.isEmpty {
                if round == 1 && !needs { break }
                var result: (windows: [RawWindow], matched: [CGWindowID: AXEntry], disallowed: [AXEntry])?
                for _ in 0..<4 { result = coherentRound(pids); if result != nil { break }; discarded += 1; usleep(120_000) }
                guard let result else { continue }      // 계속 어긋나면 이번엔 캐시를 건드리지 않는다
                windows = result.windows
                lock.lock()
                for w in windows { if let e = result.matched[w.id] {
                    if var r = byWindow[w.id], r.pid == e.pid { r.axTitle = e.title; byWindow[w.id] = r }
                    else { let o = Self.owner(for: e.pid)
                        byWindow[w.id] = Resolved(pid: e.pid, key: ItemKey(owner: o.owner, name: w.name, index: 0), appName: o.appName, axTitle: e.title) }
                    mirrorIDs.remove(w.id)
                } }
                if round == 0 { disallowedCache = result.disallowed } else { disallowedCache += result.disallowed }
                needs = forceFullWalk || windows.contains { byWindow[$0.id] == nil }
                // 복사본 모양(이름이 번들 ID·pid·빈 문자열)인 창만 복사본으로 기억한다.
                // 그 밖의 미식별 창은 다음에 다시 조회한다.
                if round == 1 || second.isEmpty { mirrorIDs = Set(windows.filter { byWindow[$0.id] == nil && mirrorLike($0) }.map { $0.id }) }
                lock.unlock()
            }
            lock.lock(); lastRoundsDiscarded = discarded; lock.unlock()
        }
        if walked {
            lock.lock()
            let left = windows.contains { byWindow[$0.id] == nil && !mirrorIDs.contains($0.id) }
            if left { walkBackoff = min(walkBackoff + 1, 4); nextWalk = Date().addingTimeInterval(pow(2, Double(walkBackoff))) }
            else { walkBackoff = 0; nextWalk = .distantPast }
            lastUnresolved = Set(windows.filter { byWindow[$0.id] == nil && !mirrorIDs.contains($0.id) }.map { $0.id })
            lock.unlock()
        }

        lock.lock(); let resolved = byWindow; let disallowed = disallowedCache; lock.unlock()
        // 같은 (owner, name) 이 여럿이면 왼쪽부터 순번을 준다.
        var counter: [String: Int] = [:]
        var out: [IdentifiedItem] = []
        var activeByOwner: [String: [(RawWindow, ItemKey, Resolved)]] = [:]
        for w in windows { guard let r = resolved[w.id] else { continue }
            let base = "\(r.key.owner)|\(r.key.name)"; let idx = counter[base, default: 0]; counter[base] = idx + 1
            let key = ItemKey(owner: r.key.owner, name: r.key.name, index: idx)
            out.append(IdentifiedItem(windowID: w.id, windowName: w.name, ownerPID: w.ownerPID, frame: w.frame, kind: .active, key: key, pid: r.pid, appName: r.appName, axTitle: r.axTitle, isOnScreen: w.onScreen))
            activeByOwner[r.pid == w.ownerPID ? "" : (r.key.owner.hasPrefix("adhoc:") ? String(r.pid) : r.key.owner), default: []].append((w, key, r))
        }
        // 비활성 디스플레이 복사본: 이름이 번들 ID(번들 없는 프로세스는 pid, Control Center 는 빈 문자열).
        // 같은 소유자의 활성 창과 폭이 같은 것끼리, 같은 폭이 여럿이면 왼쪽부터 순서대로 짝짓는다.
        var mirrorsByOwner: [String: [RawWindow]] = [:]
        for w in windows where resolved[w.id] == nil { if mirrorLike(w) { mirrorsByOwner[w.name, default: []].append(w) }
            else { out.append(IdentifiedItem(windowID: w.id, windowName: w.name, ownerPID: w.ownerPID, frame: w.frame, kind: .unknown, key: nil, pid: 0, appName: "", axTitle: "", isOnScreen: w.onScreen)) } }
        for (owner, ms) in mirrorsByOwner {
            var pool = activeByOwner[owner] ?? []
            for m in ms {
                if let i = pool.firstIndex(where: { abs($0.0.frame.width - m.frame.width) < 0.5 }) ?? (pool.count == 1 && ms.count == 1 ? 0 : nil) {
                    let (_, key, r) = pool.remove(at: i)
                    out.append(IdentifiedItem(windowID: m.id, windowName: m.name, ownerPID: m.ownerPID, frame: m.frame, kind: .mirror, key: key, pid: r.pid, appName: r.appName, axTitle: r.axTitle, isOnScreen: m.onScreen))
                } else {
                    out.append(IdentifiedItem(windowID: m.id, windowName: m.name, ownerPID: m.ownerPID, frame: m.frame, kind: .unknown, key: nil, pid: 0, appName: owner, axTitle: "", isOnScreen: m.onScreen))
                }
            }
        }
        for e in disallowed { let o = Self.owner(for: e.pid)
            out.append(IdentifiedItem(windowID: 0, windowName: "", ownerPID: 0, frame: e.frame, kind: .disallowed, key: ItemKey(owner: o.owner, name: "", index: 0), pid: e.pid, appName: o.appName, axTitle: e.title, isOnScreen: false)) }
        return out.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }
}

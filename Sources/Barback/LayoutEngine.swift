//
//  LayoutEngine.swift
//  Barback
//
//  메뉴바 배치를 지켜보고 사용자가 정한 배치로 되돌린다.
//
//  배치 규칙(왼쪽 → 오른쪽):
//    [숨김 구역: 고정하지 않은 item] [구분선] [고정한 item 을 정한 순서대로] [Barback 아이콘] [제어 센터·시계]
//  구분선은 아주 긴 status item 이라 그 왼쪽은 화면 밖으로 밀린다. 새로 생긴 item 은 macOS 가
//  맨 왼쪽에 넣으므로 숨김 구역에 들어가고, 보이는 구역에 끼어들지 않는다.
//
//  모든 작업은 직렬 큐 하나에서 돈다. 옮길 때는 사용자의 마우스 입력이 멈출 때까지 기다린다.
//

import Cocoa

final class LayoutEngine: @unchecked Sendable {
    static let shared = LayoutEngine()

    struct MoveOp: CustomStringConvertible {
        let item: BarItem
        let side: EventSynth.Side
        let target: BarItem
        var description: String { "\(item.id) → \(target.id) 의 \(side == .left ? "왼쪽" : "오른쪽")" }
    }

    private struct Hold { var until: Date; let baseline: Set<CGWindowID>; let pids: Set<pid_t>; let started = Date() }

    let queue = DispatchQueue(label: "com.joonlab.barback.engine", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var lastSignature = 0
    private var dirtySince: Date?
    private var needsArrange = true
    private var lastCapture = Date.distantPast
    private var lastDeferLog = Date.distantPast
    private var lastCheck = Date.distantPast
    private var quietUntil = Date.distantPast
    private var holds: [CGWindowID: Hold] = [:]          // 잠깐 꺼내 보여 주는 중인 item
    private var failures: [String: Int] = [:]            // item 별 옮기기 실패 횟수
    /// 세 번 연속 옮기지 못한 item. macOS 가 자리를 정하는 표시(마이크·카메라 사용 표시 등)가 여기 든다.
    /// 정한 시각까지 계획에서 빼서, 안 옮겨지는 item 하나 때문에 메뉴바를 계속 건드리지 않게 한다.
    private var stuck: [String: Date] = [:]
    /// item 별로 이번 실행에서 본 가장 넓은 폭. 글자 폭이 바뀌는 item 때문에 한도 계산이 오락가락하지 않게 한다.
    private var maxWidth: [String: [(at: Date, width: CGFloat)]] = [:]
    /// 자동 정렬은 같은 계획이 두 번 연속 나왔을 때만 실행한다(잠깐 나타났다 사라지는 표시에 반응하지 않게).
    private var lastPlanKey = ""
    /// 최근 이동 시각. 1분에 40번을 넘기면 자동 정렬을 5분 쉰다(무언가와 서로 되돌리기를 반복하는 경우).
    private var recentMoves: [Date] = []
    private var itemMoves: [String: [Date]] = [:]
    private var pausedUntil = Date.distantPast
    private var _snapshot = BarSnapshot.empty
    private let lock = NSLock()

    /// 패널·설정 창이 열려 있는 동안에는 자동 정렬을 미룬다(메인 스레드에서 설정).
    var uiBusy: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _uiBusy }
        set { lock.lock(); _uiBusy = newValue; lock.unlock() }
    }
    private var _uiBusy = false

    /// 새 스냅숏이 나올 때마다 메인 스레드에서 불린다.
    var onSnapshot: ((BarSnapshot) -> Void)?

    var snapshot: BarSnapshot { lock.lock(); defer { lock.unlock() }; return _snapshot }

    // MARK: - 감시

    func start() {
        queue.async { [self] in
            refresh(forceWalk: true)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    /// 디스플레이 구성이 바뀐 직후에는 창이 옮겨 다니므로 몇 초 쉰다.
    func noteDisplayChange() {
        queue.async { [self] in
            quietUntil = Date().addingTimeInterval(5)
            needsArrange = true
        }
    }

    /// 다음 점검 때 배치를 다시 맞춘다(설정 변경 뒤).
    func requestArrange(resetFailures: Bool = true) {
        queue.async { [self] in
            if resetFailures { failures.removeAll(); stuck.removeAll() }
            needsArrange = true
            dirtySince = Date.distantPast
        }
    }

    private func tick() {
        let sig = ItemIdentity.shared.layoutSignature()
        let now = Date()
        if sig != lastSignature {
            lastSignature = sig
            dirtySince = dirtySince ?? now
            // 한 번 더 같은 값이 나올 때까지 기다린다(배치가 움직이는 중). 다만 폭이 매초 바뀌는 item 이
            // 있으면 값이 영영 안 멈추므로, 2.5초가 지나면 그대로 진행한다.
            if let since = dirtySince, now.timeIntervalSince(since) < 2.5 { return }
        }
        releaseHoldsIfDone(now)
        // 배치 값이 그대로여도 15초마다 한 번은 다시 본다(식별이 늦게 끝난 item, 놓친 변화).
        // 식별 안 된 item 이 남아 있으면 3초마다 본다.
        let interval: TimeInterval = snapshot.items.contains { $0.role == .unknown } ? 3 : 15
        if dirtySince == nil, now.timeIntervalSince(lastCheck) > interval { dirtySince = now }
        guard dirtySince != nil || needsArrange else { return }
        if dirtySince != nil {
            dirtySince = nil
            lastCheck = now
            needsArrange = true
            refresh(forceWalk: false)
        }
        guard needsArrange, LayoutStore.shared.autoArrange, now >= quietUntil, now >= pausedUntil, !uiBusy else { return }
        arrange(auto: true)
    }

    /// 스냅숏을 새로 만들고 알린다. 그림 캡처는 너무 잦지 않게 한다.
    @discardableResult
    private func refresh(forceWalk: Bool, capture: Bool = false) -> BarSnapshot {
        let started = CFAbsoluteTimeGetCurrent()
        let snap = BarScanner.snapshot(forceFullWalk: forceWalk)
        let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
        if ms > 300 {
            let identity = ItemIdentity.shared
            Log.write("refresh: \(ms)ms items=\(snap.items.count) unknown=\(snap.items.filter { $0.role == .unknown }.count) AX 조회 앱 \(identity.lastWalkAppCount)개 \(Int(identity.lastWalkMs))ms 버린 회차 \(identity.lastRoundsDiscarded)")
        }
        lock.lock(); _snapshot = snap; lock.unlock()
        lastSignature = ItemIdentity.shared.layoutSignature()
        if capture || Date().timeIntervalSince(lastCapture) > 20 {
            lastCapture = Date()
            IconStore.shared.refresh(snap.items)
        }
        let callback = onSnapshot
        DispatchQueue.main.async { callback?(snap) }
        return snap
    }

    /// 지금 배치를 다시 읽고 그림도 새로 캡처한다(패널을 열 때).
    func refreshNow(completion: (@Sendable (BarSnapshot) -> Void)? = nil) {
        queue.async { [self] in
            let snap = refresh(forceWalk: false, capture: true)
            completion?(snap)
        }
    }

    // MARK: - 배치 계획

    /// 현재 배치를 정한 배치로 만드는 데 필요한 이동 목록. 옮길 게 없으면 빈 배열.
    func plan(for snap: BarSnapshot, pinned: [String]) -> [MoveOp] {
        guard let divider = snap.divider, let own = snap.ownIcon else { return [] }
        let now = Date()
        let held = Set(holds.filter { $0.value.until > now }.keys)
        let stuckIDs = Set(stuck.filter { $0.value > now }.keys)
        let anchor = snap.firstFixed

        // 정한 순서: 고정한 item 가운데 지금 있고 폭 한도에 들어가는 것 + Barback 아이콘.
        let visibleNow = snap.visibleSection
        // 잠깐 꺼내 둔 item 과 안 옮겨지는 item 이 차지하는 폭은 한도에서 뺀다.
        // macOS 가 자리를 정하는 표시(마이크·카메라 사용 표시)는 구분선 어느 쪽에 있든 폭을 비워 둔다
        // (이 표시는 다른 item 을 옮길 때 구분선 좌우를 오가서, 보이는 쪽만 세면 계산이 매번 뒤집힌다).
        let reservedExtra = visibleNow
            .filter { held.contains($0.windowID) || (stuckIDs.contains($0.id) && !$0.isSystemPlaced) }
            .reduce(0) { $0 + $1.frame.width }
            + snap.items.filter { $0.isSystemPlaced }.reduce(0) { $0 + $1.frame.width }
        // 안 옮겨지는 item 과 꺼내 둔 item 은 정렬 대상에서 뺀다(폭은 위에서 이미 뺐다).
        // 대상에 남겨 두면 다른 item 의 기준 창으로 쓰여 같은 이동이 되풀이된다.
        let heldIDs = Set(snap.items.filter { held.contains($0.windowID) }.map { $0.id })
        let pinned = pinned.filter { !stuckIDs.contains($0) && !heldIDs.contains($0) }
        let fits = fitting(snap: snap, pinned: pinned, extra: reservedExtra)
        var desired: [BarItem] = []
        for id in pinned where fits.contains(id) {
            if let item = snap.items.first(where: { $0.id == id && $0.role == .normal }) { desired.append(item) }
        }
        desired.append(own)
        let desiredIDs = desired.map { $0.windowID }
        let desiredSet = Set(desiredIDs)

        var ops: [MoveOp] = []
        var visible = snap.visibleSection.filter { $0.role == .normal || $0.role == .ownIcon }

        // 1) 보이는 구역에 끼어든 item 을 구분선 왼쪽으로.
        for item in visible where !desiredSet.contains(item.windowID) && !held.contains(item.windowID)
            && !stuckIDs.contains(item.id) && !item.isSystemPlaced {
            ops.append(MoveOp(item: item, side: .left, target: divider))
        }
        visible.removeAll { !desiredSet.contains($0.windowID) }

        // 2) 순서 맞추기. 이미 순서가 맞는 item(최장 공통 부분열)은 그대로 두고 나머지만 옮긴다.
        let stay = Self.lcs(visible.map { $0.windowID }, desiredIDs)
        var i = desired.count - 1
        while i >= 0 {
            let item = desired[i]
            if !stay.contains(item.windowID) {
                if i == desired.count - 1 {
                    if let anchor {
                        ops.append(MoveOp(item: item, side: .left, target: anchor))
                    } else if i > 0 {
                        ops.append(MoveOp(item: item, side: .right, target: desired[i - 1]))
                    }
                } else {
                    ops.append(MoveOp(item: item, side: .left, target: desired[i + 1]))
                }
            }
            i -= 1
        }
        return ops
    }

    /// 고정한 item 가운데 보이는 구역에 실제로 둘 것. 오른쪽 것부터 채우고, 들어가지 않는 첫 item 에서 멈춘다.
    /// 폭 합이 노치 오른쪽 공간을 넘으면 macOS 가 넘친 item 을 가리는데, 그 상태에서는 순서 이동이
    /// 제대로 반영되지 않는다. 그래서 넘치는 item 은 처음부터 숨김 구역에 둔다.
    /// 한도는 어느 화면이 활성이든 노치 화면 기준으로 잡아, 화면을 오갈 때 배치가 바뀌지 않게 한다.
    func fitting(snap: BarSnapshot, pinned: [String], extra: CGFloat = 0) -> Set<String> {
        let present = pinned.compactMap { id in snap.items.first { $0.id == id && $0.role == .normal } }
        guard let limit = BarScanner.notchLimit else { return Set(present.map { $0.id }) }
        // 최근 10분 동안 본 가장 넓은 폭을 쓴다.
        let now = Date()
        lock.lock()
        var widest: [String: CGFloat] = [:]
        for item in present {
            var history = (maxWidth[item.id] ?? []).filter { now.timeIntervalSince($0.at) < 600 }
            if history.last?.width != item.frame.width || history.isEmpty { history.append((now, item.frame.width)) }
            else { history[history.count - 1].at = now }
            maxWidth[item.id] = history
            widest[item.id] = history.map { $0.width }.max()
        }
        lock.unlock()
        let fixed = snap.items.filter { $0.role == .fixed }.reduce(0) { $0 + $1.frame.width }
        var budget = limit - fixed - (snap.ownIcon?.frame.width ?? 32) - extra
        let inVisible = Set(snap.visibleSection.map { $0.windowID })
        var out = Set<String>()
        for item in present.reversed() {
            // 이미 보이는 구역에 있는 item 은 딱 맞아도 두고, 새로 들일 item 은 6pt 여유가 있어야 들인다
            // (글자 폭이 조금씩 바뀌는 item 때문에 넣었다 뺐다 하지 않게).
            let width = widest[item.id] ?? item.frame.width
            let need = width + (inVisible.contains(item.windowID) ? 0 : 6)
            guard need <= budget else { break }
            out.insert(item.id)
            budget -= width
        }
        return out
    }

    private static func lcs(_ a: [CGWindowID], _ b: [CGWindowID]) -> Set<CGWindowID> {
        let n = a.count, m = b.count
        guard n > 0, m > 0 else { return [] }
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var i = 0, j = 0
        var stay = Set<CGWindowID>()
        while i < n, j < m {
            if a[i] == b[j] { stay.insert(a[i]); i += 1; j += 1 }
            else if dp[i + 1][j] >= dp[i][j + 1] { i += 1 } else { j += 1 }
        }
        return stay
    }

    // MARK: - 배치 적용

    /// 지금 바로 정렬한다(설정의 "지금 정렬", 처음 실행). 끝나면 남은 이동 수를 돌려준다.
    func arrangeNow(completion: (@Sendable (Int) -> Void)? = nil) {
        queue.async { [self] in
            failures.removeAll(); stuck.removeAll(); pausedUntil = .distantPast; recentMoves.removeAll()
            refresh(forceWalk: true)
            let remaining = arrange(auto: false)
            completion?(remaining)
        }
    }

    /// 엔진 큐에서 실행. 남은 이동 수를 돌려준다.
    @discardableResult
    private func arrange(auto: Bool) -> Int {
        var snap = snapshot
        var ops = plan(for: snap, pinned: LayoutStore.shared.pinned)
        guard !ops.isEmpty else { needsArrange = false; lastPlanKey = ""; return 0 }
        if auto {
            let key = ops.map { $0.description }.joined(separator: "\n")
            if key != lastPlanKey { lastPlanKey = key; return ops.count }   // 다음 점검에서도 같으면 실행
        }
        guard AXIsProcessTrusted() else {
            Log.write("arrange: 손쉬운 사용 권한이 없어 옮기지 못함")
            needsArrange = false
            return ops.count
        }
        // 사용자가 마우스를 쓰는 중이면 다음 점검으로 미룬다.
        guard EventSynth.waitForQuiet(upTo: auto ? 0.6 : 5) else {
            if Date().timeIntervalSince(lastDeferLog) > 30 {
                lastDeferLog = Date()
                Log.write("arrange: 마우스를 쓰는 중이라 \(ops.count)건을 미룸")
            }
            return ops.count
        }

        Log.write("arrange(\(auto ? "auto" : "manual")): \(ops.count)건 — " + ops.prefix(6).map { $0.description }.joined(separator: "; "))
        Log.write("arrange: 보이는 구역 = " + snap.visibleSection.map { "\($0.displayName)(\(Int($0.frame.width))\($0.onScreen ? "" : ",가려짐"))" }.joined(separator: " | "))
        var moved = 0
        var failed = 0
        EventSynth.preservingCursor {
            // 한 번 옮길 때마다 배치가 바뀌므로 매번 계획을 다시 세운다. 상한은 item 수의 두 배.
            let limit = max(8, snap.items.count * 2)
            while let op = ops.first, moved + failed < limit {
                if !EventSynth.inputIsQuiet(), !EventSynth.waitForQuiet(upTo: auto ? 0.5 : 3) { break }
                EventSynth.move(op.item.windowID, pid: op.item.ownerPID, to: op.side,
                                of: op.target.windowID, targetPID: op.target.ownerPID)
                usleep(60_000)
                snap = BarScanner.snapshot()
                ops = plan(for: snap, pinned: LayoutStore.shared.pinned)
                // 성공 여부는 다시 세운 계획으로 판단한다. 같은 item 이 여전히 첫 작업이면 안 옮겨진 것이다.
                if let next = ops.first, next.description == op.description {
                    failed += 1
                    failures[op.description, default: 0] += 1
                    Log.write("arrange: 안 옮겨짐 \(op.description)")
                    if failures[op.description, default: 0] >= 3 {
                        stuck[op.item.id] = Date().addingTimeInterval(300)
                        failures[op.description] = nil
                        Log.write("arrange: \(op.item.id) 는 옮겨지지 않아 5분 동안 그대로 둠")
                        ops = plan(for: snap, pinned: LayoutStore.shared.pinned)
                    } else {
                        usleep(150_000)
                    }
                } else {
                    moved += 1
                    failures[op.description] = nil
                }
                let stamp = Date()
                // 같은 item 을 30초에 4번 넘게 옮겼으면 무언가와 서로 되돌리는 중이다. 5분 동안 그대로 둔다.
                itemMoves[op.item.id] = (itemMoves[op.item.id] ?? []).filter { stamp.timeIntervalSince($0) < 30 } + [stamp]
                if (itemMoves[op.item.id]?.count ?? 0) > 4 {
                    stuck[op.item.id] = stamp.addingTimeInterval(300)
                    itemMoves[op.item.id] = nil
                    Log.write("arrange: \(op.item.id) 를 30초에 4번 넘게 옮겨 5분 동안 그대로 둠")
                    ops = plan(for: snap, pinned: LayoutStore.shared.pinned)
                }
                recentMoves = recentMoves.filter { stamp.timeIntervalSince($0) < 60 } + [stamp]
                if recentMoves.count > 40 {
                    pausedUntil = stamp.addingTimeInterval(300)
                    recentMoves.removeAll()
                    Log.write("arrange: 1분에 40번 넘게 옮겨 자동 정렬을 5분 쉼(다른 프로그램이 배치를 되돌리는지 확인 필요)")
                    break
                }
            }
        }
        let final = refresh(forceWalk: false, capture: moved > 0)
        let remaining = plan(for: final, pinned: LayoutStore.shared.pinned).count
        Log.write("arrange: 이동 \(moved) 실패 \(failed) 남음 \(remaining)")
        lastPlanKey = ""
        if remaining == 0 { needsArrange = false }
        return remaining
    }

    // MARK: - 숨긴 item 열기

    /// 패널에서 고른 item 의 메뉴를 연다. 숨김 구역에 있으면 보이는 구역으로 잠깐 꺼낸 뒤 누른다.
    /// 메뉴가 닫히면 다음 점검에서 숨김 구역으로 되돌아간다.
    func activate(_ picked: BarItem, right: Bool = false) {
        queue.async { [self] in
            let snap = BarScanner.snapshot()
            guard let item = snap.items.first(where: { $0.windowID == picked.windowID }) else { return }
            let before = Set(WindowServer.onScreenWindows().map { $0.id })

            if !item.onScreen {
                guard AXIsProcessTrusted() else { Log.write("activate: 손쉬운 사용 권한 없음"); return }
                // 보이는 구역의 오른쪽 끝(Barback 아이콘 왼쪽)이 가장 확실히 보이는 자리다.
                let target = snap.ownIcon ?? snap.visibleSection.last(where: { $0.onScreen })
                guard let target else { Log.write("activate: 꺼낼 자리를 찾지 못함"); return }
                holds[item.windowID] = Hold(until: Date().addingTimeInterval(8), baseline: before, pids: [item.pid != 0 ? item.pid : item.ownerPID])
                _ = EventSynth.waitForQuiet(upTo: 1.0)
                let ok = EventSynth.preservingCursor { () -> Bool in
                    // 노치 화면에서 자리가 모자라면 보이는 구역의 왼쪽 item 부터 숨김 구역으로 비킨다.
                    // (넘친 채로 두면 macOS 가 왼쪽 item 들의 순서를 뒤섞는다. 비킨 item 은 다음 정렬 때 돌아온다.)
                    if let limit = snap.visibleLimit, let divider = snap.divider {
                        var room = limit - BarScanner.notchMargin - snap.visibleUsedWidth
                        for victim in snap.visibleSection where room < item.frame.width && victim.role == .normal && !victim.isSystemPlaced {
                            if EventSynth.move(victim.windowID, pid: victim.ownerPID, to: .left, of: divider.windowID, targetPID: divider.ownerPID) {
                                room += victim.frame.width
                            }
                        }
                    }
                    return EventSynth.move(item.windowID, pid: item.ownerPID, to: .left, of: target.windowID, targetPID: target.ownerPID)
                }
                guard ok else {
                    Log.write("activate: 꺼내기 실패 \(item.id)")
                    holds[item.windowID] = nil
                    needsArrange = true
                    return
                }
                usleep(120_000)   // 옮긴 뒤 item 이 다시 그려질 시간
            }
            let fresh = BarScanner.snapshot().items.first(where: { $0.windowID == item.windowID }) ?? item
            Activator.press(fresh, right: right)
            if holds[item.windowID] != nil { needsArrange = true }
        }
    }

    /// 꺼내 둔 item 의 메뉴가 닫혔으면 붙잡아 둔 것을 푼다(그러면 다음 정렬에서 숨김 구역으로 돌아간다).
    private func releaseHoldsIfDone(_ now: Date) {
        guard !holds.isEmpty else { return }
        let onScreen = WindowServer.onScreenWindows()
        for (wid, hold) in holds {
            let menuOpen = onScreen.contains {
                !hold.baseline.contains($0.id) && hold.pids.contains($0.pid) && $0.layer > 0 && $0.layer != 25
            }
            if menuOpen, now.timeIntervalSince(hold.started) < 120 {
                holds[wid]?.until = now.addingTimeInterval(2)   // 닫힌 뒤 2초 더 둔다(길어도 2분)
            } else if hold.until <= now {
                holds[wid] = nil
                needsArrange = true
            }
        }
    }
}

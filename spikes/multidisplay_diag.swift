// 멀티 디스플레이 진단 — RevealPanel 빈칸 원인 추적
//
// Barback 의 실제 스캔 경로(CGS 열거 + CGSGetScreenRectForWindow + 메인 디스플레이 필터)를
// 그대로 재현해, 보조모니터 연결 상태에서 어떤 윈도우가 어느 디스플레이로 잡히고
// 무엇이 필터를 통과/탈락하는지 덤프한다. (캡처 권한 불필요 — 지오메트리만)
//
// 빌드:  swiftc -O spikes/multidisplay_diag.swift -o /tmp/barback-diag
// 실행:  /tmp/barback-diag

import Cocoa

typealias CGSConnectionID = Int32
@_silgen_name("CGSMainConnectionID") func CGSMainConnectionID() -> CGSConnectionID
@_silgen_name("CGSGetWindowCount") func CGSGetWindowCount(_ c: CGSConnectionID, _ t: CGSConnectionID, _ o: inout Int32) -> CGError
@_silgen_name("CGSGetProcessMenuBarWindowList") func CGSGetProcessMenuBarWindowList(_ c: CGSConnectionID, _ t: CGSConnectionID, _ n: Int32, _ l: UnsafeMutablePointer<CGWindowID>, _ o: inout Int32) -> CGError
@_silgen_name("CGSGetScreenRectForWindow") func CGSGetScreenRectForWindow(_ c: CGSConnectionID, _ w: CGWindowID, _ r: inout CGRect) -> CGError

func menuBarWindowIDs() -> [CGWindowID] {
    let cid = CGSMainConnectionID()
    var total: Int32 = 0
    guard CGSGetWindowCount(cid, 0, &total) == .success, total > 0 else { return [] }
    var list = [CGWindowID](repeating: 0, count: Int(total))
    var real: Int32 = 0
    let r = list.withUnsafeMutableBufferPointer { CGSGetProcessMenuBarWindowList(cid, 0, total, $0.baseAddress!, &real) }
    guard r == .success else { return [] }
    return Array(list[..<Int(real)])
}
func frame(_ id: CGWindowID) -> CGRect? {
    var rect = CGRect.zero
    return CGSGetScreenRectForWindow(CGSMainConnectionID(), id, &rect) == .success ? rect : nil
}

// === 디스플레이 배치 ===
print("=== 디스플레이 배치 ===")
var dispCount: UInt32 = 0
CGGetActiveDisplayList(0, nil, &dispCount)
var displays = [CGDirectDisplayID](repeating: 0, count: Int(dispCount))
CGGetActiveDisplayList(dispCount, &displays, &dispCount)
let mainID = CGMainDisplayID()
for d in displays {
    let b = CGDisplayBounds(d)
    let tag = d == mainID ? " ◄ MAIN(메뉴바 home)" : ""
    print(String(format: "  display %u  bounds=(x %.0f, y %.0f, w %.0f, h %.0f)%@", d, b.minX, b.minY, b.width, b.height, tag))
}
let mainBounds = CGDisplayBounds(mainID)

func whichDisplay(_ f: CGRect) -> String {
    for d in displays where CGDisplayBounds(d).intersects(f) {
        return d == mainID ? "MAIN" : "sec(\(d))"
    }
    return "none?"
}

// === 메타데이터 ===
let all = (CGWindowListCopyWindowInfo([], kCGNullWindowID) as? [[String: Any]]) ?? []
var meta: [CGWindowID: (pid: Int, name: String, owner: String)] = [:]
for info in all {
    guard let n = info[kCGWindowNumber as String] as? Int else { continue }
    meta[CGWindowID(n)] = (info[kCGWindowOwnerPID as String] as? Int ?? 0,
                           info[kCGWindowName as String] as? String ?? "",
                           info[kCGWindowOwnerName as String] as? String ?? "")
}
let onScreen = Set(((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [])
    .filter { ($0[kCGWindowLayer as String] as? Int) == 25 }
    .compactMap { $0[kCGWindowNumber as String] as? Int }.map { CGWindowID($0) })

// === 메뉴바 윈도우 전수 덤프 (Barback 의 candidate 필터 그대로 적용) ===
let ids = menuBarWindowIDs()
print("\n=== 메뉴바 윈도우 \(ids.count)개 (CGS 열거) — candidate 필터 적용 결과 ===")
print(String(format: "%-5@ %-22@ %-7@ %8@ %6@ %6@ %5@  %-6@ %-7@ %@",
    "keep" as NSString, "owner" as NSString, "pid" as NSString, "x" as NSString, "y" as NSString,
    "w" as NSString, "h" as NSString, "disp" as NSString, "onScr" as NSString, "name" as NSString))

struct C { let id: CGWindowID; let f: CGRect; let owner: String; let name: String; let onScr: Bool; let disp: String }
var passX: [C] = []        // X-only 필터(현재 Barback 로직) 통과분
var passXY: [C] = []       // X+Y(rect 교차) 필터 통과분 — 제안 로직

for id in ids {
    guard let f = frame(id), f.width > 5, f.width < 300, f.height < 60 else { continue }
    let m = meta[id]
    let owner = m?.owner ?? "?"
    let name = m?.name ?? ""
    if owner == "Window Server" || name == "Menubar" { continue }
    let disp = whichDisplay(f)
    let onScr = onScreen.contains(id)
    let keptX = f.midX >= mainBounds.minX - 2 && f.midX <= mainBounds.maxX + 2          // 현재 로직
    let keptXY = mainBounds.intersects(f)                                                // 제안 로직
    let c = C(id: id, f: f, owner: owner, name: name, onScr: onScr, disp: disp)
    if keptX { passX.append(c) }
    if keptXY { passXY.append(c) }
    let mark = keptX ? (keptXY ? "X+Y" : "X만") : (keptXY ? "Y만" : "  -")
    print(String(format: "%-5@ %-22@ %-7d %8.0f %6.0f %6.0f %5.0f  %-6@ %-7@ %@",
        mark as NSString, owner as NSString, m?.pid ?? -1, f.minX, f.minY, f.width, f.height,
        disp as NSString, (onScr ? "yes" : "HIDDEN") as NSString, name))
}

print("\n=== 요약 ===")
print("현재 X만 필터 통과: \(passX.count)개  → 디스플레이 분포: \(Dictionary(grouping: passX, by: {$0.disp}).mapValues{$0.count})")
print("제안 X+Y 필터 통과: \(passXY.count)개  → 디스플레이 분포: \(Dictionary(grouping: passXY, by: {$0.disp}).mapValues{$0.count})")
let xOnly = passX.filter { c in !passXY.contains { $0.id == c.id } }
print("⚠️ X만 통과(보조모니터 오염 의심): \(xOnly.count)개 — \(xOnly.map{ "\($0.owner)@\(Int($0.f.minX)),\(Int($0.f.minY))" })")

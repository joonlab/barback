// 캡처 진단 — 각 메뉴바 status item 윈도우를 SCK로 캡처해 blank 여부 측정.
// 두 디스플레이 copy를 모두 캡처해, 어느 쪽이 실제 픽셀을 담고 어느 쪽이 비어있는지 비교.
//
// 빌드:  swiftc -O spikes/capture_diag.swift -o /tmp/barback-capdiag
// 실행:  /tmp/barback-capdiag         (← 화면기록 권한 프롬프트 1회; Barback.app과 무관)

import Cocoa
import ScreenCaptureKit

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
    _ = list.withUnsafeMutableBufferPointer { CGSGetProcessMenuBarWindowList(cid, 0, total, $0.baseAddress!, &real) }
    return Array(list[..<Int(real)])
}
func frame(_ id: CGWindowID) -> CGRect? {
    var r = CGRect.zero
    return CGSGetScreenRectForWindow(CGSMainConnectionID(), id, &r) == .success ? r : nil
}

// CGImage 의 평균 알파 + 휘도 분산 → blank 판정.
func stats(_ cg: CGImage) -> (avgAlpha: Double, lumaVar: Double) {
    let w = cg.width, h = cg.height
    guard w > 0, h > 0 else { return (0, 0) }
    let bpr = w * 4
    var buf = [UInt8](repeating: 0, count: bpr * h)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr,
                              space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0,0) }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    var aSum = 0.0, lSum = 0.0, lSqSum = 0.0
    let n = w * h
    for i in 0..<n {
        let r = Double(buf[i*4]), g = Double(buf[i*4+1]), b = Double(buf[i*4+2]), a = Double(buf[i*4+3])
        aSum += a
        let l = 0.299*r + 0.587*g + 0.114*b
        lSum += l; lSqSum += l*l
    }
    let avgA = aSum / Double(n)
    let mean = lSum / Double(n)
    let varL = max(0, lSqSum/Double(n) - mean*mean)
    return (avgA, varL)
}

let sema = DispatchSemaphore(value: 0)
Task {
    let mainID = CGMainDisplayID()
    let mainB = CGDisplayBounds(mainID)
    let all = (CGWindowListCopyWindowInfo([], kCGNullWindowID) as? [[String: Any]]) ?? []
    var meta: [CGWindowID: (name: String, owner: String)] = [:]
    for info in all {
        guard let n = info[kCGWindowNumber as String] as? Int else { continue }
        meta[CGWindowID(n)] = (info[kCGWindowName as String] as? String ?? "",
                               info[kCGWindowOwnerName as String] as? String ?? "")
    }
    guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
        print("SCShareableContent 실패 (화면기록 권한 거부?)"); sema.signal(); return
    }
    let scByID = Dictionary(content.windows.map { (CGWindowID($0.windowID), $0) }, uniquingKeysWith: { a, _ in a })

    struct R { let disp: String; let name: String; let x: Int; let inSC: Bool; let a: Double; let v: Double; let blank: Bool }
    var rows: [R] = []
    for id in menuBarWindowIDs() {
        guard let f = frame(id), f.width > 5, f.width < 300, f.height < 60 else { continue }
        let m = meta[id]
        if m?.owner == "Window Server" || m?.name == "Menubar" { continue }
        let onMain = f.midX >= mainB.minX - 2 && f.midX <= mainB.maxX + 2
        let disp = onMain ? "MAIN" : "sec"
        var a = -1.0, v = -1.0, blank = false
        let inSC = scByID[id] != nil
        if let scWin = scByID[id] {
            let cfg = SCStreamConfiguration()
            cfg.width = max(2, Int(f.width*2)); cfg.height = max(2, Int(f.height*2)); cfg.showsCursor = false
            let filt = SCContentFilter(desktopIndependentWindow: scWin)
            if let cg = try? await SCScreenshotManager.captureImage(contentFilter: filt, configuration: cfg) {
                let s = stats(cg); a = s.avgAlpha; v = s.lumaVar
                blank = a < 6 || v < 2     // 거의 투명하거나 균일 → blank
            }
        }
        rows.append(R(disp: disp, name: (m?.name.isEmpty == false ? m!.name : "(system)"),
                      x: Int(f.minX), inSC: inSC, a: a, v: v, blank: blank))
    }
    rows.sort { $0.disp != $1.disp ? $0.disp < $1.disp : $0.x < $1.x }
    print(String(format: "%-5@ %-34@ %6@ %5@ %7@ %8@  %@",
        "disp" as NSString,"name" as NSString,"x" as NSString,"inSC" as NSString,
        "avgA" as NSString,"lumaVar" as NSString,"verdict" as NSString))
    for r in rows {
        let verdict = !r.inSC ? "NO-SCWIN" : (r.blank ? "■ BLANK" : "ok")
        print(String(format: "%-5@ %-34@ %6d %5@ %7.1f %8.1f  %@",
            r.disp as NSString, r.name as NSString, r.x, (r.inSC ? "y":"n") as NSString, r.a, r.v, verdict))
    }
    let mainBlank = rows.filter{$0.disp=="MAIN" && $0.inSC && $0.blank}.count
    let mainOk = rows.filter{$0.disp=="MAIN" && $0.inSC && !$0.blank}.count
    let secBlank = rows.filter{$0.disp=="sec" && $0.inSC && $0.blank}.count
    let secOk = rows.filter{$0.disp=="sec" && $0.inSC && !$0.blank}.count
    print("\n요약  MAIN: ok=\(mainOk) blank=\(mainBlank)   sec: ok=\(secOk) blank=\(secBlank)")
    print("(이 진단을 '커서를 보조모니터에 둔 상태'와 '빌트인에 둔 상태' 각각에서 실행해 비교)")
    sema.signal()
}
sema.wait()

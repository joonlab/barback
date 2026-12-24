//
//  IconStore.swift
//  Barback
//
//  메뉴바 item 그림 저장소.
//  - 패널은 여기 있는 그림으로 바로 뜬다. 캡처는 뒤에서 한 번에 하나만 돌고, 끝나면 알린다.
//  - 키는 창 번호가 아니라 item 식별 문자열이라 앱·Barback 을 다시 띄워도 맞는다. 디스크에도 둔다.
//  - 캡처는 창 묶음을 한 장으로 합성해 받아 프레임으로 자른다. 화면 밖 item 도 그림이 나온다.
//

import Cocoa
import CryptoKit

final class IconStore: @unchecked Sendable {
    static let shared = IconStore()

    private let lock = NSLock()
    private var memory: [String: NSImage] = [:]
    private var onDisk: Set<String> = []
    private var running = false
    private var pending: [BarItem]?
    private var _lightGlyphs = true
    private let queue = DispatchQueue(label: "com.joonlab.barback.capture", qos: .userInitiated)
    private let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("com.joonlab.barback/icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// 그림이 갱신되면 메인 스레드에서 불린다.
    var onUpdate: (() -> Void)?

    /// 캡처된 글리프가 밝은색인가(어두운 메뉴바). 패널 배경을 고르는 데 쓴다.
    var lightGlyphs: Bool { lock.lock(); defer { lock.unlock() }; return _lightGlyphs }

    private func fileURL(_ id: String) -> URL {
        let digest = SHA256.hash(data: Data(id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".png")
    }

    /// 저장된 캡처 그림(메모리 → 디스크).
    func capturedImage(for id: String) -> NSImage? {
        lock.lock()
        if let img = memory[id] { lock.unlock(); return img }
        lock.unlock()
        guard !id.hasPrefix("wid:"), let img = NSImage(contentsOf: fileURL(id)), img.isValid else { return nil }
        // 디스크 그림은 2배 해상도로 저장돼 있다.
        if let rep = img.representations.first {
            img.size = NSSize(width: CGFloat(rep.pixelsWide) / 2, height: CGFloat(rep.pixelsHigh) / 2)
        }
        lock.lock(); memory[id] = img; onDisk.insert(id); lock.unlock()
        return img
    }

    /// 패널·설정에 그릴 그림과, 그것이 실제 캡처인지 여부.
    func image(for item: BarItem) -> (image: NSImage, captured: Bool) {
        if let img = capturedImage(for: item.id) { return (img, true) }
        if item.pid != 0, let icon = NSRunningApplication(processIdentifier: item.pid)?.icon {
            let copy = icon.copy() as! NSImage
            copy.size = NSSize(width: 20, height: 20)
            return (copy, false)
        }
        let symbol = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        symbol.isTemplate = true
        return (symbol, false)
    }

    /// item 들을 뒤에서 캡처한다. 진행 중이면 마지막 요청 하나만 이어서 돈다.
    func refresh(_ items: [BarItem]) {
        let targets = items.filter { $0.role == .normal || $0.role == .unknown }
        guard !targets.isEmpty else { return }
        lock.lock()
        if running { pending = targets; lock.unlock(); return }
        running = true
        lock.unlock()
        queue.async { [self] in
            var next: [BarItem]? = targets
            while let batch = next {
                let changed = capture(batch)
                if changed { DispatchQueue.main.async { [weak self] in self?.onUpdate?() } }
                lock.lock()
                next = pending; pending = nil
                if next == nil { running = false }
                lock.unlock()
            }
        }
    }

    // MARK: - 캡처

    private func capture(_ items: [BarItem]) -> Bool {
        let started = CFAbsoluteTimeGetCurrent()
        // 프레임은 캡처 직전에 다시 읽는다(오래된 프레임으로 자르면 어긋난다).
        var frames: [(item: BarItem, frame: CGRect)] = items.compactMap {
            guard let f = WindowServer.frame($0.windowID), f.width > 1, f.width < 400 else { return nil }
            return ($0, f)
        }
        frames.sort { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }

        // 가까이 붙은 창끼리 묶는다. 구분선 때문에 숨김 구역은 수천 pt 떨어져 있고,
        // 한 장이 너무 넓으면 WindowServer 가 텍스처 한도(16384px)를 넘긴다.
        var clusters: [[(item: BarItem, frame: CGRect)]] = []
        for entry in frames {
            if let last = clusters.last?.last, let first = clusters.last?.first,
               abs(last.frame.minY - entry.frame.minY) < 1,
               entry.frame.minX - last.frame.maxX < 120,
               entry.frame.maxX - first.frame.minX < 3000 {
                clusters[clusters.count - 1].append(entry)
            } else {
                clusters.append([entry])
            }
        }

        var captured: [String: CGImage] = [:]
        for cluster in clusters {
            let union = cluster.reduce(CGRect.null) { $0.union($1.frame) }
            var done = false
            if cluster.count > 1, let composite = WindowServer.compositeImage(of: cluster.map { $0.item.windowID }) {
                let sx = CGFloat(composite.width) / union.width
                let sy = CGFloat(composite.height) / union.height
                // 배율이 정수가 아니면 좌표를 믿을 수 없다 → 창별로 다시.
                if sx >= 1, abs(sx - sx.rounded()) < 0.02, abs(sx - sy) < 0.1 {
                    for entry in cluster {
                        let r = CGRect(x: (entry.frame.minX - union.minX) * sx, y: (entry.frame.minY - union.minY) * sx,
                                       width: entry.frame.width * sx, height: entry.frame.height * sx).integral
                        if let crop = composite.cropping(to: r), !Self.isBlank(crop) { captured[entry.item.id] = crop }
                    }
                    done = true
                }
            }
            if !done {
                for entry in cluster {
                    if let img = WindowServer.compositeImage(of: [entry.item.windowID]), !Self.isBlank(img) {
                        captured[entry.item.id] = img
                    }
                }
            }
        }

        var changed = false
        var brightSum = 0.0, brightCount = 0
        for entry in frames {
            guard let cg = captured[entry.item.id] else { continue }   // 실패하면 이전 그림을 그대로 둔다
            let scale = max(1, (CGFloat(cg.width) / entry.frame.width).rounded())
            let image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
            let id = entry.item.id
            lock.lock()
            let old = memory[id]
            memory[id] = image
            let needsDisk = !id.hasPrefix("wid:") && (!onDisk.contains(id) || old?.size != image.size)
            if needsDisk { onDisk.insert(id) }
            lock.unlock()
            changed = true
            if needsDisk, let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                try? data.write(to: fileURL(id), options: .atomic)
            }
            if let b = Self.glyphBrightness(cg) { brightSum += b; brightCount += 1 }
        }
        if brightCount > 0 {
            lock.lock(); _lightGlyphs = (brightSum / Double(brightCount)) > 0.5; lock.unlock()
        }
        let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
        if ms > 400 || captured.count < frames.count {
            Log.write("capture: \(captured.count)/\(frames.count) clusters=\(clusters.count) \(ms)ms")
        }
        return changed
    }

    private static func rgba(_ cg: CGImage) -> (data: [UInt8], width: Int, height: Int)? {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, w * h < 4_000_000 else { return nil }
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (data, w, h) : nil
    }

    /// 비투명 픽셀이 사실상 없으면 빈 그림.
    static func isBlank(_ cg: CGImage) -> Bool {
        guard let (data, w, h) = rgba(cg) else { return true }
        var n = 0
        var i = 3
        while i < data.count { if data[i] > 16 { n += 1 }; i += 4 }
        return Double(n) / Double(w * h) < 0.004
    }

    /// 불투명 픽셀의 평균 밝기(0~1). 색이 강한 아이콘은 뺀다(단색 글리프만 본다).
    private static func glyphBrightness(_ cg: CGImage) -> Double? {
        guard let (data, _, _) = rgba(cg) else { return nil }
        var sum = 0.0, n = 0
        var i = 0
        while i < data.count {
            let a = Double(data[i + 3])
            if a > 128 {
                let r = Double(data[i]) / a, g = Double(data[i + 1]) / a, b = Double(data[i + 2]) / a
                if max(r, g, b) - min(r, g, b) < 0.15 { sum += (r + g + b) / 3; n += 1 }
            }
            i += 4
        }
        return n > 20 ? sum / Double(n) : nil
    }
}

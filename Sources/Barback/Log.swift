//
//  Log.swift
//  Barback
//
//  진단 로그. ~/Library/Logs/Barback.log 에 한 줄씩 남긴다(1MB 넘으면 이전 파일 하나만 보관).
//

import Foundation

enum Log {
    private static let queue = DispatchQueue(label: "com.joonlab.barback.log")
    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("Barback.log")
    }()
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
    /// true 면 표준 출력에도 찍는다(--dump 같은 명령행 실행용).
    nonisolated(unsafe) static var echo = false

    static func write(_ message: @autoclosure () -> String) {
        let text = message()
        let now = Date()
        queue.async {
            let line = "\(formatter.string(from: now)) \(text)\n"
            if echo { FileHandle.standardOutput.write(Data(line.utf8)) }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int, size > 1_000_000 {
                let old = url.deletingPathExtension().appendingPathExtension("old.log")
                _ = try? FileManager.default.replaceItemAt(old, withItemAt: url)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }

    /// 대기 중인 로그를 모두 쓴다(종료 직전).
    static func flush() { queue.sync {} }
}

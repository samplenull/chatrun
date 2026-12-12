import Foundation
import CryptoKit
import Darwin

public struct RunRecord: Codable, Equatable {
    public enum Status: String, Codable { case starting, running, cancelling, succeeded, failed, cancelled, interrupted
        public var active: Bool { self == .starting || self == .running || self == .cancelling }
    }
    public let id: UUID
    public let target: Target
    public let project: String?
    public let fingerprint: String
    public let startedAt: Date
    public var finishedAt: Date?
    public var duration: TimeInterval?
    public var status: Status
    public var exitCode: Int32?
    public var error: String?

    public static func fingerprint(script: String, target: Target) -> String {
        let fields = [target.path, target.common ?? "", target.branch ?? "", script]
        var data = Data()
        for field in fields {
            let bytes = Data(field.utf8)
            data.append(contentsOf: "\(bytes.count):".utf8)
            data.append(bytes)
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public final class RunStore {
    public static let previewLimit = 64 * 1024
    private let directory: URL
    private let fm = FileManager.default
    private var lockFD: Int32 = -1

    public init(directory: URL) throws {
        self.directory = directory.appendingPathComponent("runs", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try fm.createDirectory(at: self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.directory.path)
        let lock = directory.appendingPathComponent("runner.lock").path
        lockFD = Darwin.open(lock, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else { throw ContextError("Cannot open runner lock.") }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD); lockFD = -1
            throw ContextError("Another instance is using this run store.")
        }
        // A previous app may have died without recording a final exit status.
        for var record in history() where record.status.active {
            record.status = .interrupted
            record.error = "Previous app exited without a confirmed result. Detached processes may still be running."
            record.finishedAt = Date()
            record.duration = nil
            try save(record)
        }
    }
    deinit { if lockFD >= 0 { close(lockFD) } }

    public func runDirectory(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func scriptURL(_ id: UUID) -> URL { runDirectory(id).appendingPathComponent("script.sh") }
    public func logURL(_ id: UUID) -> URL { runDirectory(id).appendingPathComponent("output.log") }

    func create(script: String, target: Target, project: String?) throws -> RunRecord {
        let record = RunRecord(id: UUID(), target: target, project: project,
            fingerprint: RunRecord.fingerprint(script: script, target: target),
            startedAt: Date(), status: .starting)
        let folder = runDirectory(record.id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            guard fm.createFile(atPath: scriptURL(record.id).path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o600]),
                  fm.createFile(atPath: logURL(record.id).path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
                throw ContextError("Cannot create run files.")
            }
            try save(record)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
        return record
    }

    func save(_ record: RunRecord) throws {
        let url = runDirectory(record.id).appendingPathComponent("metadata.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(record).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func history() -> [RunRecord] {
        let folders = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> RunRecord? in
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  let data = try? Data(contentsOf: folder.appendingPathComponent("metadata.json")),
                  let record = try? JSONDecoder().decode(RunRecord.self, from: data), record.id == id else { return nil }
            return record
        }.sorted { $0.startedAt > $1.startedAt }
    }

    public func script(_ id: UUID) throws -> String {
        try String(contentsOf: scriptURL(id), encoding: .utf8)
    }

    public func preview(_ id: UUID) throws -> Data {
        let file = try FileHandle(forReadingFrom: logURL(id))
        defer { try? file.close() }
        let size = try file.seekToEnd()
        let limit = UInt64(Self.previewLimit)
        try file.seek(toOffset: size > limit ? size - limit : 0)
        return try file.read(upToCount: Self.previewLimit) ?? Data()
    }

    public func rawOutput(_ id: UUID) throws -> Data { try Data(contentsOf: logURL(id)) }

    public func report(_ record: RunRecord) throws -> String {
        let script = try script(record.id)
        let data = try preview(record.id)
        let size = (try fm.attributesOfItem(atPath: logURL(record.id).path)[.size] as? NSNumber)?.uint64Value ?? 0
        let prefix = size > UInt64(Self.previewLimit) ? "[Earlier output omitted; full raw log saved locally.]\n" : ""
        let output = OutputText.plain(data)
        let error = record.error.map { "\n[runner error] \($0)" } ?? ""
        return """
        [cwd] \(record.target.path)
        [git] \(record.target.branch ?? "-")
        [status] \(record.status.rawValue)
        [exit code] \(record.exitCode.map(String.init) ?? "-")\(error)

        [script]
        \(script)

        [output]
        \(prefix)\(output)
        """
    }
}

// Strip terminal control sequences from plain reports. Never interpret OSC,
// DCS, cursor movement, clipboard sequences, hyperlinks or device commands.
public enum OutputText {
    public enum Color: Equatable { case indexed(Int), rgb(Int, Int, Int) }
    public struct Span: Equatable {
        public let text: String
        public let color: Color?
        public let bold: Bool
    }

    public static func plain(_ data: Data) -> String { spans(data).map(\.text).joined() }

    public static func spans(_ data: Data) -> [Span] {
        let bytes = [UInt8](data)
        var result: [Span] = []
        var pending = Data()
        var color: Color?
        var bold = false
        var i = 0
        var lastWasCR = false
        func flush() {
            guard !pending.isEmpty else { return }
            result.append(Span(text: String(decoding: pending, as: UTF8.self), color: color, bold: bold))
            pending.removeAll(keepingCapacity: true)
        }
        func sgr(_ parameters: ArraySlice<UInt8>) {
            guard let text = String(bytes: parameters, encoding: .ascii),
                  text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ";") }) else { return }
            let parts = text.split(separator: ";", omittingEmptySubsequences: false)
            let values = parts.isEmpty ? [0] : parts.map { $0.isEmpty ? 0 : (Int($0) ?? -1) }
            var j = 0
            while j < values.count {
                let value = values[j]; j += 1
                switch value {
                case 0: color = nil; bold = false
                case 1: bold = true
                case 22: bold = false
                case 30...37: color = .indexed(value - 30)
                case 90...97: color = .indexed(value - 90 + 8)
                case 39: color = nil
                case 38, 48:
                    guard j < values.count else { return }
                    let mode = values[j]; j += 1
                    if mode == 5, j < values.count {
                        let index = values[j]; j += 1
                        if value == 38, (0...255).contains(index) { color = .indexed(index) }
                    } else if mode == 2, j + 2 < values.count {
                        let rgb = Array(values[j..<j+3]); j += 3
                        if value == 38, rgb.allSatisfy({ (0...255).contains($0) }) {
                            color = .rgb(rgb[0], rgb[1], rgb[2])
                        }
                    } else { return }
                default: break
                }
            }
        }
        while i < bytes.count {
            let byte = bytes[i]; i += 1
            if byte == 27 {
                guard i < bytes.count else { break }
                let kind = bytes[i]; i += 1
                if kind == 91 {
                    let start = i
                    while i < bytes.count {
                        let b = bytes[i]; i += 1
                        if b >= 0x40 && b <= 0x7e {
                            if b == 109 { flush(); sgr(bytes[start..<i-1]) }
                            break
                        }
                    }
                } else if [UInt8(93), 80, 88, 94, 95].contains(kind) {
                    while i < bytes.count {
                        let b = bytes[i]; i += 1
                        if b == 7 { break }
                        if b == 27, i < bytes.count, bytes[i] == 92 { i += 1; break }
                    }
                } else {
                    var b = kind
                    while b >= 0x20 && b <= 0x2f && i < bytes.count { b = bytes[i]; i += 1 }
                }
            } else if byte == 13 {
                pending.append(10); lastWasCR = true
            } else if byte == 10 {
                if !lastWasCR { pending.append(byte) }
                lastWasCR = false
            } else if byte == 9 || (byte >= 32 && byte != 127) {
                pending.append(byte); lastWasCR = false
            }
        }
        flush()
        return result
    }
}

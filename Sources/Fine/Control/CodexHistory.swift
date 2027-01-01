import Foundation

/// A query gets a fresh snapshot of just its Codex store. A continued rollout
/// belongs to the UUID before the underscore, never to the appended UUID.
struct CodexHistory: Equatable {
    struct File: Equatable {
        let url: URL
        let size: UInt64
        private let inode: UInt64
        private let device: Int32
        private let modified: Int
        private let modifiedNanos: Int
        private let changed: Int
        private let changedNanos: Int

        init?(_ url: URL, directory: Bool = false) {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            self.init(url, info: info, directory: directory)
        }

        private init?(_ url: URL, info: stat, directory: Bool = false) {
            guard (info.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG), info.st_size >= 0 else { return nil }
            self.url = url
            size = UInt64(info.st_size)
            inode = info.st_ino
            device = info.st_dev
            modified = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }

        func openForReading() throws -> FileHandle {
            let handle = try FileHandle(forReadingFrom: url)
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0, File(url, info: info) == self else {
                try? handle.close()
                throw Failure.changed
            }
            return handle
        }

        var compressed: Bool { url.pathExtension == "zst" }
        var name: String {
            (compressed ? url.deletingPathExtension() : url).lastPathComponent
        }
    }

    let id: String
    /// Chronological segments. A compressor can briefly leave two copies.
    let segments: [[File]]

    /// Keep the names in just one store, never its text. A directory's own
    /// timestamps change on entry creation, replacement or removal. A file
    /// append changes no directory, so every requested file is checked again.
    private struct Paths {
        let directories: [File]
        let files: [String: [URL]]

        func current(in root: URL) -> Bool {
            directories.first?.url == root &&
                directories.allSatisfy { File($0.url, directory: true) == $0 }
        }

        static func scan(_ root: URL) -> Paths? {
            guard let first = File(root, directory: true) else { return nil }
            var complete = true
            guard let cursor = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles], errorHandler: { _, _ in complete = false; return false }
            ) else { return nil }
            var directories = [first]
            var files: [String: [URL]] = [:]
            for case let url as URL in cursor {
                guard let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                else { return nil }
                if info.isSymbolicLink == true { continue }
                if info.isDirectory == true {
                    guard let directory = File(url, directory: true) else { return nil }
                    directories.append(directory)
                } else if let id = owner(of: url.lastPathComponent) {
                    files[id, default: []].append(url)
                }
            }
            return complete ? Paths(directories: directories, files: files) : nil
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastPaths: Paths?

    static func index(in root: URL, ids: Set<String>) -> [String: CodexHistory] {
        guard !ids.isEmpty else { return [:] }
        let folder = root.resolvingSymlinksInPath()
        let paths: Paths
        if let cached = lock.withLock({ lastPaths }), cached.current(in: folder) {
            paths = cached
        } else {
            guard let fresh = Paths.scan(folder) else { return [:] }
            paths = fresh
            lock.withLock { lastPaths = fresh }
        }
        var byOwner: [String: [File]] = [:]
        for key in Set(ids.map({ $0.lowercased() })) {
            guard let urls = paths.files[key] else { continue }
            let files = urls.compactMap { File($0) }
            if files.count == urls.count { byOwner[key] = files }
        }
        var result: [String: CodexHistory] = [:]
        for (key, files) in byOwner {
            let groups = Dictionary(grouping: files, by: \.name)
            let segments = groups.keys.sorted().map { name in
                groups[name, default: []].sorted { $0.url.path < $1.url.path }
            }
            result[key] = CodexHistory(id: key, segments: segments)
        }
        return result
    }

    static func owner(of name: String) -> String? {
        guard name.hasPrefix("rollout-") else { return nil }
        var stem = name[...]
        if stem.hasSuffix(".zst") { stem = stem.dropLast(4) }
        guard stem.hasSuffix(".jsonl") else { return nil }
        stem = stem.dropLast(6)
        if stem.dropLast(36).last == "_", UUID(uuidString: String(stem.suffix(36))) != nil {
            stem = stem.dropLast(37)
        }
        if stem.dropLast(36).last == "-", UUID(uuidString: String(stem.suffix(36))) != nil {
            return stem.suffix(36).lowercased()
        }
        // Legacy short names are matched as a whole, not as UUID prefixes.
        guard let dash = stem.lastIndex(of: "-"), stem.index(after: dash) < stem.endIndex else { return nil }
        let legacy = stem[stem.index(after: dash)...]
        guard !legacy.contains("_") else { return nil }
        return legacy.lowercased()
    }

    static let decoder: URL? = ["/usr/bin/zstd", "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"]
        .first(where: FileManager.default.isExecutableFile(atPath:))
        .map { URL(fileURLWithPath: $0) }

    enum Failure: Error { case unavailable, damaged, conflicting, wrongOwner, changed }

    /// Decompress to a pipe. Never persist a second transcript or pass its path
    /// to a shell. Publish results only once the decoder has checked the frame.
    private static func stream<T>(_ file: File, decoder: URL?,
                                  _ read: (FileHandle) throws -> T) throws -> T {
        let input = try file.openForReading()
        defer { try? input.close() }
        if !file.compressed { return try read(input) }
        guard let decoder else { throw Failure.unavailable }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = decoder
        process.arguments = ["-qdc"]
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        let result = Result { try read(pipe.fileHandleForReading) }
        try? pipe.fileHandleForReading.close()
        ended.wait()
        guard process.terminationStatus == 0 else { throw Failure.damaged }
        return try result.get()
    }

    /// Never let a partial plain copy hide a later correction. When both exist
    /// they must have an identical prefix, otherwise the source is ambiguous.
    private func resolve(_ copies: [File], decoder: URL?) throws -> File {
        let files = copies
        guard let first = files.first, files.allSatisfy({ $0.size > 0 }) else { throw Failure.damaged }
        if files.count == 1 { return first }
        guard files.count == 2, let plain = files.first(where: { !$0.compressed }),
              let archive = files.first(where: \.compressed) else { throw Failure.conflicting }
        return try Self.stream(archive, decoder: decoder) { source in
            let handle = try plain.openForReading()
            defer { try? handle.close() }
            var length: UInt64 = 0
            while let chunk = try source.read(upToCount: 131_072), !chunk.isEmpty {
                let shared = min(UInt64(chunk.count), plain.size - min(length, plain.size))
                if shared > 0 {
                    guard let bytes = try handle.read(upToCount: Int(shared)),
                          bytes == chunk.prefix(Int(shared)) else { throw Failure.conflicting }
                }
                length += UInt64(chunk.count)
            }
            return length > plain.size ? archive : plain
        }
    }

    func messages(limit: Int, decoder: URL? = Self.decoder) -> [HarnessTranscript.Message]? {
        guard limit > 0 else { return [] }
        var result: [HarnessTranscript.Message] = []
        var newer = Set<String>()
        do {
            // Suffix UUIDs are not chronological. When several segments start
            // in the same second, consider every one even for a one-line tail.
            let starts = Dictionary(grouping: segments) { $0[0].name.prefix("rollout-0000-00-00T00-00-00".count) }
            for start in starts.keys.sorted(by: >) {
                guard result.count < limit else { break }
                let remaining = limit - result.count
                var combined: [HarnessTranscript.Message] = []
                let group = starts[start, default: []]
                for copies in group.reversed() {
                    let file = try resolve(copies, decoder: decoder)
                    let part = try readSegment(file, decoder: decoder, limit: remaining, newer: &newer)
                    combined = part + combined
                }
                if group.count > 1 && combined.allSatisfy({ $0.timestamp != nil }) {
                    combined.sort { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) }
                }
                if result.isEmpty && combined.isEmpty && segments.count > 1 { throw Failure.damaged }
                result = Array(combined.suffix(remaining)) + result
            }
            return result
        } catch {
            // An earlier segment is never a safe substitute for a missing tail.
            return nil
        }
    }

    private func readSegment(_ file: File, decoder: URL?, limit: Int, newer: inout Set<String>) throws
        -> [HarnessTranscript.Message] {
        var ids = Set<String>()
        let seen = newer
        func record(_ row: [String: Any]) -> HarnessTranscript.Message? {
            guard let message = HarnessTranscript.codexMessage(row),
                  let payload = row["payload"] as? [String: Any] else { return nil }
            if let thread = payload["thread_id"] as? String, thread.lowercased() != id { return nil }
            if let item = payload["item"] as? [String: Any], let key = item["id"] as? String,
               !key.isEmpty {
                guard !seen.contains(key) else { return nil }
                ids.insert(key)
            }
            return message
        }
        let part = try Self.stream(file, decoder: decoder) { stream in
            try forward(stream, limit: limit, parse: record)
        }
        newer.formUnion(ids)
        return part
    }

    private func verify(_ row: [String: Any]) throws {
        guard row["type"] as? String == "session_meta" else { return }
        guard let fields = row["payload"] as? [String: Any],
              let owner = fields["id"] as? String, owner.lowercased() == id else {
            throw Failure.wrongOwner
        }
    }

    private static let identityMarkers = ["session_meta", "event_msg", "user_message", "UserMessage"]
        .map { Data($0.utf8) }

    /// Both plain and compressed records need the same ownership checks,
    /// including a second header before a one-message tail.
    private func forward(_ stream: FileHandle, limit: Int,
                         parse: ([String: Any]) -> HarnessTranscript.Message?) throws -> [HarnessTranscript.Message] {
        var messages: [HarnessTranscript.Message] = []
        var pending = Data()
        var first = true
        var skipping = false
        func consume(_ line: Data) throws {
            guard !line.isEmpty else { return }
            if !first && !HarnessTranscript.possibleCodexEvent(line) { return }
            guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                if line.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) { return }
                // A writer can stop in a partial non-message. A recognizable
                // damaged user event must never expose its predecessor as final.
                if first || Self.identityMarkers.contains(where: { line.range(of: $0) != nil }) {
                    throw Failure.damaged
                }
                return
            }
            first = false
            try verify(row)
            if let message = parse(row) {
                messages.append(message)
                if messages.count >= limit * 2 { messages.removeFirst(limit) }
            }
        }
        // FileHandle can return autoreleased Foundation buffers on macOS.
        // Include the read in each pool so concurrent scans release them as they go.
        while true {
            let more = try autoreleasepool {
                guard let chunk = try stream.read(upToCount: 131_072), !chunk.isEmpty else { return false }
                var start = chunk.startIndex
                for lf in HarnessTranscript.newlines(in: chunk) {
                    if skipping {
                        skipping = false
                    } else if pending.isEmpty {
                        try consume(chunk[start..<lf])
                    } else {
                        pending.append(chunk[start..<lf])
                        try consume(pending)
                        pending.removeAll(keepingCapacity: false)
                    }
                    start = lf + 1
                }
                if !skipping {
                    pending.append(chunk[start...])
                    if !first && !HarnessTranscript.possibleCodexEvent(pending) {
                        pending.removeAll(keepingCapacity: false)
                        skipping = true
                    }
                }
                return true
            }
            if !more { break }
        }
        try consume(pending)
        guard !first else { throw Failure.damaged }
        return Array(messages.suffix(limit))
    }
}

import Darwin
import Foundation

struct StructureCache: Sendable {
    let directory: URL

    init(directory: URL?) {
        let base = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Tidemark", isDirectory: true)
        self.directory = base.appendingPathComponent("StructureData/v1", isDirectory: true)
    }

    func data(_ key: String) -> Data? { try? Data(contentsOf: file(key)) }

    func read<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        try? readIfPresent(key, as: type)
    }

    /// 历史行情不能靠重新取一页恢复。只有文件不存在时才允许从空缓存开始。
    func readIfPresent<T: Decodable>(_ key: String, as type: T.Type = T.self) throws -> T? {
        do {
            let contents = try Data(contentsOf: file(key))
            return try JSONDecoder().decode(type, from: contents)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw StructureError("缓存文件无法读取")
        }
    }

    func write<T: Encodable>(_ value: T, as key: String) throws {
        try writeData(JSONEncoder().encode(value), as: key)
    }

    func writeData(_ data: Data, as key: String) throws {
        do {
            try data.write(to: file(key), options: .atomic)
        } catch {
            throw StructureError("无法写入结构数据缓存")
        }
    }

    func withRefreshLock<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw StructureError("无法创建结构数据缓存目录")
        }
        let lock = file("refresh.lock")
        // flock can wait for the other process. Keep the wait off Swift's task executor.
        let descriptor: Int32 = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let descriptor = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
                if descriptor >= 0 {
                    var result: Int32
                    repeat { result = flock(descriptor, LOCK_EX) } while result != 0 && errno == EINTR
                    if result == 0 {
                        continuation.resume(returning: descriptor)
                        return
                    }
                    close(descriptor)
                }
                continuation.resume(throwing: StructureError("无法锁定结构数据缓存"))
            }
        }
        defer { close(descriptor) }
        try Task.checkCancellation()
        return try await operation()
    }

    private func file(_ key: String) -> URL { directory.appendingPathComponent(key) }
}

actor StructureRefreshQueue {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
    }

    func release() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

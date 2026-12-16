import Foundation
import TidemarkCore

extension Notification.Name {
    /// 某只票的结构算好了：object 是代码，userInfo["data"] 是 tidemark/structure-view JSON。
    static let structureViewUpdated = Notification.Name("TidemarkStructureViewUpdated")
    /// 某只票的结构没算成：object 是代码，userInfo["message"] 是给用户看的原因。
    static let structureViewFailed = Notification.Name("TidemarkStructureViewFailed")
    /// 批量重算的进度变了：读 StructureCenter.batch 与 lastBatch。
    static let structureBatchChanged = Notification.Name("TidemarkStructureBatchChanged")
}

/// 结构计算的调度：同一只票同时只算一次；批量重算排队，最多两只一起算。
/// 算完发通知，打开着的结构窗口、菜单、自选管理窗口跟着更新。只在用户触发时计算（加入自选、点重算）。
@MainActor
final class StructureCenter {
    struct Batch: Equatable {
        var done = 0
        var failed = 0
        var total = 0
    }

    private let service: StructureService
    var onDailyHistoryChanged: ((String) -> Void)?
    private var inFlight: [String: Task<Data, Error>] = [:]
    private var queue: [Security] = []
    private var active = 0
    private static let parallel = 2

    /// 正在进行的批量重算；没有时为 nil。
    private(set) var batch: Batch?
    /// 最近一次完成的批量重算。
    private(set) var lastBatch: Batch?

    init(service: StructureService = StructureService()) {
        self.service = service
    }

    static func supports(_ symbol: String) -> Bool {
        StructureService.supportsStructure(symbol: symbol)
    }

    func lastView(_ symbol: String) -> Data? {
        service.lastView(symbol: symbol)
    }

    func isComputing(_ symbol: String) -> Bool {
        inFlight[symbol] != nil
    }

    /// 取最新数据算一次；同一只票正在算时等那一次的结果。成功或失败都会发通知。
    @discardableResult
    func compute(_ security: Security) async throws -> Data {
        let symbol = security.symbol
        if let running = inFlight[symbol] { return try await running.value }
        let service = self.service
        let task = Task.detached { try await service.compute(symbol: symbol, name: security.name) }
        inFlight[symbol] = task
        do {
            let data = try await task.value
            inFlight[symbol] = nil
            onDailyHistoryChanged?(symbol)
            NotificationCenter.default.post(name: .structureViewUpdated, object: symbol, userInfo: ["data": data])
            return data
        } catch {
            inFlight[symbol] = nil
            NotificationCenter.default.post(name: .structureViewFailed, object: symbol,
                                            userInfo: ["message": Self.message(for: error)])
            throw error
        }
    }

    /// 最新 K 线接到上次算好的结构后面（结构不重算），返回这个级别的 `{bars, ma, macd}`。
    func live(_ symbol: String, level: String, view: Data, quote: Quote? = nil,
              minutes: LiveMinutes? = nil) async throws -> Data {
        try await service.live(symbol: symbol, level: level, view: view, quote: quote, minutes: minutes)
    }

    func fillDailyGap(for quote: Quote) async throws -> Date? {
        guard let fetchedAt = try await service.fillDailyGap(for: quote) else { return nil }
        onDailyHistoryChanged?(quote.symbol)
        return fetchedAt
    }

    /// 把这些票的分钟线取回来并入缓存，一只一只取；不算结构，不发通知。
    /// 正在重算的票跳过（重算自己会取）。返回是否每一只都取成了。
    func updateBars(_ securities: [Security]) async -> Bool {
        let service = self.service
        var complete = true
        var seen = Set<String>()
        for security in securities where Self.supports(security.symbol) && seen.insert(security.symbol).inserted {
            let symbol = security.symbol
            if isComputing(symbol) { continue }
            do {
                try await Task.detached { try await service.updateBars(symbol: symbol) }.value
            } catch {
                complete = false
            }
        }
        return complete
    }

    /// 在后台排队重算这些票（不支持结构的跳过，已在队列里的不重复排）。
    func enqueue(_ securities: [Security]) {
        let waiting = Set(queue.map(\.symbol))
        var seen = Set<String>()
        let targets = securities.filter {
            Self.supports($0.symbol) && !waiting.contains($0.symbol) && seen.insert($0.symbol).inserted
        }
        guard !targets.isEmpty else { return }
        queue += targets
        var current = batch ?? Batch()
        current.total += targets.count
        batch = current
        postBatch()
        pump()
    }

    private func pump() {
        while active < Self.parallel, !queue.isEmpty {
            let next = queue.removeFirst()
            active += 1
            Task { [weak self] in
                var ok = true
                do { try await self?.compute(next) } catch { ok = false }
                self?.finishOne(ok: ok)
            }
        }
    }

    private func finishOne(ok: Bool) {
        active -= 1
        batch?.done += 1
        if !ok { batch?.failed += 1 }
        if queue.isEmpty, active == 0 {
            lastBatch = batch
            batch = nil
        }
        postBatch()
        pump()
    }

    private func postBatch() {
        NotificationCenter.default.post(name: .structureBatchChanged, object: self)
    }

    /// 进度的一句话说明，给菜单和自选管理窗口用；没有进行中或刚完成的批量时为 nil。
    func batchNote() -> String? {
        if let batch {
            return "结构：正在重算 \(batch.done)/\(batch.total)"
        }
        guard let last = lastBatch else { return nil }
        return last.failed == 0
            ? "结构：已重算 \(last.total) 只"
            : "结构：已重算 \(last.total) 只，其中 \(last.failed) 只没算成"
    }

    static func message(for error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return text.isEmpty ? "结构没算成" : text
    }
}

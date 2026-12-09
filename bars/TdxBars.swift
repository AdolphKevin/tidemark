import Foundation

enum TdxBars {
    private static let pageSize = 800

    static func fetch(_ index: TdxIndex, period: Period, client: TdxClient,
                      allHistory: Bool = false) async throws -> [Bar] {
        try await client.withConnection { stream in
            var pages: [[Bar]] = []
            var start = 0
            while let offset = UInt16(exactly: start) {
                try Task.checkCancellation()
                let body = try await client.send(request(index, period: period, start: offset), on: stream)
                let page = try decode(body, period: period)
                if pages.isEmpty && page.isEmpty {
                    throw StructureError("通达信行情服务器没有返回 K 线")
                }
                pages.append(page)
                if !allHistory || page.count < pageSize {
                    return pages.reversed().flatMap { $0 }
                }
                start += pageSize
            }
            throw StructureError("通达信 K 线历史超出服务器可查询范围")
        }
    }

    private static func request(_ index: TdxIndex, period: Period, start: UInt16) -> Data {
        let category: UInt16
        switch period {
        case .daily: category = 9
        case .thirtyMinutes: category = 2
        case .fifteenMinutes: category = 1
        case .fiveMinutes: category = 0
        }
        // 0x052d 指数 K 线：偏移从最新一根往前数，每页最多 800 根。
        var packet = Data([0x0c, 0x01, 0x08, 0x64, 0x01, 0x01, 0x1c, 0x00, 0x1c, 0x00, 0x2d, 0x05])
        packet.append(littleEndian: UInt16(index.market))
        packet.append(contentsOf: index.code.utf8)
        packet.append(littleEndian: category)
        packet.append(littleEndian: 1)
        packet.append(littleEndian: start)
        packet.append(littleEndian: UInt16(pageSize))
        packet.append(Data(count: 10))
        return packet
    }

    private static func decode(_ body: Data, period: Period) throws -> [Bar] {
        var reader = TdxProtocol.Reader(bytes: [UInt8](body), position: 0)
        guard let count = reader.uint16(), count <= pageSize else { throw TdxError.badResponse }
        var bars: [Bar] = []
        bars.reserveCapacity(count)
        // 每页首根的价格基准为零，之后的开盘价以同页上一根收盘价为基准。
        var previousClose = 0.0
        for _ in 0..<count {
            guard let timestamp = reader.uint32(),
                  let openDelta = reader.varint(), let closeDelta = reader.varint(),
                  let highDelta = reader.varint(), let lowDelta = reader.varint(),
                  let volumeBits = reader.uint32(), reader.skip(8) // 成交额、上涨家数、下跌家数。
            else { throw TdxError.badResponse }
            // 成交量按回包的小端单精度浮点数读取，保留原单位。
            let volume = Double(Float(bitPattern: volumeBits))
            guard volume.isFinite else { throw TdxError.badResponse }
            let open = previousClose + Double(openDelta)
            let close = open + Double(closeDelta)
            bars.append(Bar(time: time(timestamp, period: period), open: open / 1000,
                            high: (open + Double(highDelta)) / 1000, low: (open + Double(lowDelta)) / 1000,
                            close: close / 1000, volume: volume))
            previousClose = close
        }
        return bars
    }

    private static func time(_ raw: UInt32, period: Period) -> String {
        let value = Int(raw)
        if period == .daily {
            return String(format: "%04d-%02d-%02d", value / 10_000, value / 100 % 100, value % 100)
        }
        let date = value & 0xffff
        let year = (date >> 11) + 2004
        let monthAndDay = date % 2048
        let minutes = value >> 16
        // 通达信有时把上午最后一根标成 13:00，统一用上午实际收盘时间。
        let end = minutes == 13 * 60 ? 11 * 60 + 30 : minutes
        return String(format: "%04d-%02d-%02d %02d:%02d", year, monthAndDay / 100, monthAndDay % 100,
                      end / 60, end % 60)
    }
}

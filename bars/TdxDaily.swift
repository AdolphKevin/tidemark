import Foundation
import zlib

struct TdxDaily {
    let http: MarketHTTP
    let cache: StructureCache

    struct Version: Codable, Equatable {
        let modified: String
        let length: Int
        let etag: String?
    }

    struct Archive {
        let url: URL
        let version: Version
    }

    private struct Directory: Codable {
        let version: Version
        let entries: Int
        let offset: Int
        let bytes: Data
    }

    private struct Member {
        let offset: Int
        let compressed: Int
        let uncompressed: Int
        let method: Int
        let checksum: UInt32
    }

    func open() async throws -> Archive {
        // The CDN can otherwise keep serving yesterday's archive after a new release.
        let stamp = Int(Date().timeIntervalSince1970)
        let url = URL(string: "https://data.tdx.com.cn/vipdoc/hsjday.zip?t=\(stamp)")!
        let head = try await http.headers(url, source: "通达信日线包")
        guard let modified = head.value(forHTTPHeaderField: "Last-Modified"),
              let lengthHeader = head.value(forHTTPHeaderField: "Content-Length"),
              let length = Int(lengthHeader), length >= 22 else {
            throw StructureError("通达信日线包缺少版本或长度")
        }
        return Archive(url: url, version: .init(modified: modified, length: length,
                                                etag: head.value(forHTTPHeaderField: "ETag")))
    }

    func bars(_ instrument: Instrument, in archive: Archive) async throws -> [Bar] {
        let name = Data("\(instrument.exchange)\\lday\\\(instrument.symbol).day".utf8)
        let directory = try await loadDirectory(archive)
        let member = try findMember(name, in: directory, symbol: instrument.symbol)
        let header = try await range(member.offset..<(member.offset + 30), in: archive)
        guard header.u32(0) == 0x04034b50, header.u16(6) & 1 == 0, header.u16(8) == member.method,
              header.u16(26) == name.count else {
            throw StructureError("通达信日线成员的文件头无效")
        }
        let prefix = name.count + header.u16(28)
        let start = member.offset + 30
        let end = start + prefix + member.compressed
        guard end <= directory.offset else { throw StructureError("通达信日线成员超出数据范围") }
        let entry = try await range(start..<end, in: archive)
        guard entry.prefix(name.count) == name else { throw StructureError("通达信日线成员代码不符") }

        let compressed = Data(entry.dropFirst(prefix))
        let raw = try member.method == 8 ? unzip(compressed, size: member.uncompressed) : compressed
        guard raw.count == member.uncompressed, raw.count % 32 == 0, !raw.isEmpty,
              raw.withUnsafeBytes({ crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count)) }) == member.checksum else {
            throw StructureError("通达信日线数据长度或校验值无效")
        }
        return decode(raw, instrument: instrument)
    }

    private func loadDirectory(_ archive: Archive) async throws -> Directory {
        let key = "tdx-directory.json"
        if let cached: Directory = cache.read(key), cached.version == archive.version { return cached }

        let length = archive.version.length
        var tail = try await range((length - 22)..<length, in: archive, suffix: true)
        if tail.u32(0) != 0x06054b50 || tail.u16(20) != 0 {
            tail = try await range(max(0, length - 65_557)..<length, in: archive, suffix: true)
        }
        guard let offset = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
            tail.u32($0) == 0x06054b50 && $0 + 22 + tail.u16($0 + 20) == tail.count
        }),
        tail.u16(offset + 4) == 0, tail.u16(offset + 6) == 0,
        tail.u16(offset + 8) == tail.u16(offset + 10) else {
            throw StructureError("通达信日线包缺少有效的 ZIP 尾记录")
        }

        let entries = tail.u16(offset + 10)
        let size = Int(tail.u32(offset + 12))
        let start = Int(tail.u32(offset + 16))
        guard entries > 0, entries < 65_535, size > 0, size <= 8_000_000,
              start + size <= length - tail.count + offset else {
            throw StructureError("通达信日线包中央目录范围无效")
        }
        let bytes = try await range(start..<(start + size), in: archive)
        let directory = Directory(version: archive.version, entries: entries, offset: start, bytes: bytes)
        try cache.write(directory, as: key)
        return directory
    }

    private func findMember(_ name: Data, in directory: Directory, symbol: String) throws -> Member {
        let data = directory.bytes
        var offset = 0
        for _ in 0..<directory.entries {
            guard offset + 46 <= data.count, data.u32(offset) == 0x02014b50 else {
                throw StructureError("通达信日线包中央目录损坏")
            }
            let nameEnd = offset + 46 + data.u16(offset + 28)
            let next = nameEnd + data.u16(offset + 30) + data.u16(offset + 32)
            guard next <= data.count else { throw StructureError("通达信日线包中央目录长度无效") }

            if data[(offset + 46)..<nameEnd] == name {
                let compressed = Int(data.u32(offset + 20))
                let uncompressed = Int(data.u32(offset + 24))
                let start = Int(data.u32(offset + 42))
                let method = data.u16(offset + 10)
                guard data.u16(offset + 8) & 1 == 0, [0, 8].contains(method),
                      data.u16(offset + 34) == 0, compressed > 0, compressed <= 5_000_000,
                      uncompressed > 0, uncompressed <= 5_000_000, start + 30 <= directory.offset else {
                    throw StructureError("通达信日线成员的压缩方式或范围无效")
                }
                return Member(offset: start, compressed: compressed, uncompressed: uncompressed,
                              method: method, checksum: data.u32(offset + 16))
            }
            offset = next
        }
        throw StructureError("通达信日线包缺少 \(symbol) 的日线")
    }

    private func range(_ range: Range<Int>, in archive: Archive, suffix: Bool = false) async throws -> Data {
        var request = URLRequest(url: archive.url)
        request.setValue(suffix ? "bytes=-\(range.count)" : "bytes=\(range.lowerBound)-\(range.upperBound - 1)",
                         forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let etag = archive.version.etag { request.setValue(etag, forHTTPHeaderField: "If-Match") }
        let (data, response) = try await http.fetch(request, source: "通达信日线包分段读取", status: [206],
                                                    limit: range.count)
        guard data.count == range.count,
              response.value(forHTTPHeaderField: "Last-Modified") == archive.version.modified,
              response.value(forHTTPHeaderField: "ETag") == archive.version.etag,
              response.value(forHTTPHeaderField: "Content-Range") ==
                "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(archive.version.length)" else {
            throw StructureError("通达信日线包分段范围或版本不符，请重算")
        }
        return data
    }

    private func unzip(_ compressed: Data, size: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw StructureError("无法初始化通达信日线解压")
        }
        defer { inflateEnd(&stream) }
        var output = Data(count: size)
        let result = compressed.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { bytes in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = UInt32(compressed.count)
                stream.next_out = bytes.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = UInt32(size)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END, stream.total_out == size, stream.total_in == compressed.count else {
            throw StructureError("通达信日线成员解压失败")
        }
        return output
    }

    private func decode(_ data: Data, instrument: Instrument) -> [Bar] {
        let priceDivisor = instrument.kind == .fund ? 1000.0 : 100.0
        // TDX stocks and funds store shares, indices store lots. Tencent supplies lots.
        let volumeDivisor = instrument.kind == .index ? 1.0 : 100.0
        return stride(from: 0, to: data.count, by: 32).map { offset in
            let date = data.u32(offset)
            let time = String(format: "%04u-%02u-%02u", date / 10_000, date / 100 % 100, date % 100)
            return Bar(time: time, open: Double(data.u32(offset + 4)) / priceDivisor,
                       high: Double(data.u32(offset + 8)) / priceDivisor,
                       low: Double(data.u32(offset + 12)) / priceDivisor,
                       close: Double(data.u32(offset + 16)) / priceDivisor,
                       volume: Double(data.u32(offset + 24)) / volumeDivisor)
        }
    }
}

private extension Data {
    func u16(_ offset: Int) -> Int {
        Int(self[offset]) | Int(self[offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }
}

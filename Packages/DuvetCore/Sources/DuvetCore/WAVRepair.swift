import Foundation

/// Reads a WAV's length from its header, and puts right the header of a
/// recording that was never finished.
///
/// A WAV says at its start how much audio it holds, which is only written
/// when the file is closed. If the app or the Mac goes down before that, all
/// the audio is there but the file claims to be empty.
enum WAVRepair {
    /// What a file's header says, and what the file really holds.
    struct Header: Equatable {
        var bytesPerSecond: Int
        var blockAlign: Int
        /// Where the audio starts, in bytes.
        var dataStart: Int
        /// How much audio the header claims, in bytes.
        var dataSize: Int
        /// The size in the file's first line.
        var riffSize: Int
        var fileSize: Int

        /// Bytes after the start of the audio.
        var available: Int { fileSize - dataStart }
        var duration: Double { Double(min(dataSize, available)) / Double(bytesPerSecond) }
    }

    /// The header of the WAV at `url`; nil if it isn't one this reads.
    static func header(of url: URL) -> Header? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd(), let fileSize = Int(exactly: end) else { return nil }
        func read(_ count: Int, at offset: Int) -> [UInt8]? {
            guard offset >= 0, offset + count <= fileSize, (try? file.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? file.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        }
        guard let top = read(12, at: 0), name(top, 0) == "RIFF", name(top, 8) == "WAVE" else { return nil }
        var format: (bytesPerSecond: Int, blockAlign: Int)?
        var offset = 12
        for _ in 0..<64 {
            guard let head = read(8, at: offset) else { return nil }
            let size = number(head, 4)
            if name(head, 0) == "data" {
                guard let format, format.bytesPerSecond > 0, format.blockAlign > 0 else { return nil }
                return Header(bytesPerSecond: format.bytesPerSecond, blockAlign: format.blockAlign,
                              dataStart: offset + 8, dataSize: size, riffSize: number(top, 4), fileSize: fileSize)
            }
            if name(head, 0) == "fmt ", let body = read(16, at: offset + 8) {
                format = (number(body, 8), Int(body[12]) | Int(body[13]) << 8)
            }
            offset += 8 + size + size % 2
        }
        return nil
    }

    /// Makes the header of the unfinished recording at `url` say how much
    /// audio it holds. Only ever changes the two sizes in the header, and
    /// only when everything after the header is audio; true if it did.
    static func repair(_ url: URL) -> Bool {
        guard let header = header(of: url), isUnfinished(header, at: url) else { return false }
        let size = header.available / header.blockAlign * header.blockAlign
        guard size > 0, let data = UInt32(exactly: size), let riff = UInt32(exactly: header.dataStart + size - 8),
              let file = try? FileHandle(forUpdating: url) else { return false }
        defer { try? file.close() }
        func write(_ value: UInt32, at offset: Int) throws {
            try file.seek(toOffset: UInt64(offset))
            try file.write(contentsOf: withUnsafeBytes(of: value.littleEndian) { Data($0) })
        }
        do {
            try write(data, at: header.dataStart - 4)
            try write(riff, at: 4)
            try file.synchronize()
            return true
        } catch {
            return false
        }
    }

    /// Whether the header claims less audio than follows it, with nothing
    /// but audio following.
    private static func isUnfinished(_ header: Header, at url: URL) -> Bool {
        let claimed = header.dataStart + header.dataSize + header.dataSize % 2
        guard claimed < header.fileSize, header.available >= header.blockAlign else { return false }
        // A finished file says so in its first line too.
        if header.dataSize > 0, header.riffSize + 8 >= claimed, header.riffSize > 0 { return false }
        return !hasChunks(from: claimed, to: header.fileSize, in: url)
    }

    /// Whether what's between `start` and `end` reads as further chunks
    /// (notes, markers, artwork), rather than audio.
    private static func hasChunks(from start: Int, to end: Int, in url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? file.close() }
        var offset = start
        while offset < end {
            guard end - offset >= 8, (try? file.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? file.read(upToCount: 8), data.count == 8 else { return false }
            let head = [UInt8](data)
            guard head[0..<4].allSatisfy({ (32...126).contains($0) }) else { return false }
            offset += 8 + number(head, 4)
            // The last one's padding is sometimes left off.
            if offset == end { return true }
            offset += number(head, 4) % 2
        }
        return offset == end
    }

    private static func name(_ bytes: [UInt8], _ i: Int) -> String {
        String(decoding: bytes[i..<(i + 4)], as: UTF8.self)
    }

    private static func number(_ bytes: [UInt8], _ i: Int) -> Int {
        Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24
    }
}

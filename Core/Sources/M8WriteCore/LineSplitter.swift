import Foundation

/// Bytes that are not text. Repairing them could rename a field and silently drop its part of the answer.
public struct DamagedStream: LocalizedError {
    public var errorDescription: String? { StreamMessage.interrupted }
}

/// Splits a byte stream into lines at CR, LF or CRLF only.
/// `AsyncSequence.lines` also splits at U+2028, which is legal inside a JSON string and would tear an event in two.
public struct LineSplitter: Sendable {
    private var buffer: [UInt8] = []
    private var endedWithReturn = false

    public init() {}

    /// Returns a line once its end arrives.
    public mutating func add(_ byte: UInt8) throws(DamagedStream) -> String? {
        let followsReturn = endedWithReturn
        endedWithReturn = byte == 0x0D
        if byte == 0x0A, followsReturn { return nil }
        guard byte == 0x0A || byte == 0x0D else { buffer.append(byte); return nil }
        return try take()
    }

    /// The last line, when the stream ended without a line break.
    public mutating func finish() throws(DamagedStream) -> String? { buffer.isEmpty ? nil : try take() }

    private mutating func take() throws(DamagedStream) -> String {
        defer { buffer.removeAll(keepingCapacity: true) }
        guard let line = String(validating: buffer, as: UTF8.self) else { throw DamagedStream() }
        return line
    }
}

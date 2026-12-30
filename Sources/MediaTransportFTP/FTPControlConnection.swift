import Foundation
import MediaTransportCore

final class FTPControlConnection {
    private let socket: FTPSocket
    private var buffer = Data()
    private static let maxReplyBytes = 64 * 1_024

    init(socket: FTPSocket) {
        self.socket = socket
    }

    var usesIPv4: Bool { socket.usesIPv4 }

    func readReply() async throws -> FTPReply {
        var parser = FTPReplyParser()
        while true {
            let line = try await readLine()
            if let reply = try parser.consume(line: line) {
                return reply
            }
        }
    }

    @discardableResult
    func send(_ command: String) async throws -> FTPReply {
        let payload = Data((command + "\r\n").utf8)
        try await socket.send(payload)
        return try await readReply()
    }

    @discardableResult
    func sendExpectingCompletion(_ command: String) async throws -> FTPReply {
        let reply = try await send(command)
        guard reply.isPositiveCompletion else {
            throw FTPProtocolError.unexpectedReply(code: reply.code)
        }
        return reply
    }

    private func readLine() async throws -> String {
        let crlf = Data([0x0D, 0x0A])
        while true {
            if let range = buffer.range(of: crlf) {
                let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                return String(decoding: lineData, as: UTF8.self)
            }
            guard buffer.count <= Self.maxReplyBytes else {
                throw FTPProtocolError.malformedReply
            }
            let (data, isComplete) = try await socket.receive(maximumLength: 8 * 1_024)
            if !data.isEmpty { buffer.append(data) }
            if isComplete, buffer.range(of: crlf) == nil {
                if buffer.isEmpty { throw MediaTransportError.transport(code: -1) }
                let lineData = buffer
                buffer.removeAll(keepingCapacity: false)
                return String(decoding: lineData, as: UTF8.self)
            }
        }
    }

    func cancel() {
        socket.cancel()
    }
}

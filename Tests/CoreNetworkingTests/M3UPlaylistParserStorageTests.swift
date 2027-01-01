import CoreNetworking
import Foundation
import XCTest

final class M3UPlaylistParserStorageTests: XCTestCase {
    func testCopiesOfPartiallyBufferedStreamsRemainIndependent() throws {
        var first = M3UPlaylistParser().makeStream()
        try first.append(Data("#EXTM3U\n#EXTINF:-1 tvg-id=\"station\",Café\nhttps://fixture.invalid/".utf8))
        var second = first
        try first.append(Data("one".utf8))
        try second.append(Data("two".utf8))
        let firstResult = try first.finish()
        let secondResult = try second.finish()
        XCTAssertEqual(firstResult.channels.first?.streamURL?.absoluteString, "https://fixture.invalid/one")
        XCTAssertEqual(secondResult.channels.first?.streamURL?.absoluteString, "https://fixture.invalid/two")
        XCTAssertEqual(firstResult.channels.first?.name, "Café")
        XCTAssertEqual(secondResult.channels.first?.name, "Café")
        XCTAssertNotEqual(firstResult.channels.first?.id, secondResult.channels.first?.id)
    }

    func testLatin1FallbackIsIdenticalForByteAndChunkInput() throws {
        var data = Data("#EXTM3U\r\n#EXTINF:-1,Caf".utf8)
        data.append(0xE9)
        data.append(Data("\r\nhttps://fixture.invalid/live".utf8))
        var bytes = M3UPlaylistParser().makeStream()
        for byte in data { try bytes.append(byte) }
        let byteResult = try bytes.finish()
        let chunkResult = try M3UPlaylistParser().parse(data)
        XCTAssertEqual(byteResult.entryCount, 1)
        XCTAssertEqual(byteResult.skippedEntryCount, 0)
        XCTAssertEqual(byteResult.channels.first?.name, "Café")
        XCTAssertEqual(chunkResult.channels.first?.name, "Café")
        XCTAssertEqual(byteResult.channels.first?.id, chunkResult.channels.first?.id)
    }

    func testCappedLineStorageRecoversAcrossSplitUnicodeSeparators() throws {
        let limit = M3UPlaylistParser.maximumLineBytes
        for extra in [0, 1, 10_000] {
            var stream = M3UPlaylistParser().makeCatalogStream()
            try stream.append(Data("#EXTM3U\n".utf8))
            let comment = Data(("#" + String(repeating: "x", count: limit - 1 + extra)).utf8)
            try stream.append(comment)
            XCTAssertLessThanOrEqual(stream.bufferedByteCount, limit + 3)
            // U+2028 may straddle transport chunks, even just beyond the line cap.
            for byte in "\u{2028}".utf8 { try stream.append(byte) }
            XCTAssertEqual(stream.bufferedByteCount, 0)
            try stream.append(Data("#EXTINF:-1,Kept\nhttps://fixture.invalid/live".utf8))
            let result = try stream.finish()
            XCTAssertEqual(result.entryCount, 1)
            XCTAssertEqual(result.skippedEntryCount, 0)
            XCTAssertEqual(stream.takeCatalogEntries().map(\.channel.name), ["Kept"])
        }
    }
}

import CryptoKit
import Foundation
import XCTest
@testable import CoreNetworking

final class RepeatableSealerTests: XCTestCase {
    func testEqualContentsSealToEqualBytesAndAnythingElseDiffers() throws {
        let key = SymmetricKey(data: Data(repeating: 3, count: 32))
        let sealer = RepeatableSealer(key: key)
        let contents = Data("record".utf8), context = Data("source".utf8)
        let sealed = try sealer.seal(contents, authenticating: context)
        XCTAssertEqual(try RepeatableSealer(key: key).seal(contents, authenticating: context), sealed)
        XCTAssertEqual(try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key, authenticating: context), contents)
        let identity = sealed.prefix(RepeatableSealer.identityLength)
        let others = [
            try sealer.seal(Data("recorD".utf8), authenticating: context),
            try sealer.seal(contents, authenticating: Data("other".utf8)),
            // The same bytes split differently between context and contents.
            try sealer.seal(Data("erecord".utf8), authenticating: Data("sourc".utf8)),
            try RepeatableSealer(key: SymmetricKey(data: Data(repeating: 4, count: 32))).seal(contents, authenticating: context)
        ]
        for other in others { XCTAssertNotEqual(other.prefix(RepeatableSealer.identityLength), identity) }
    }

    func testSessionsThatNeverReadTheCacheDoNotStoreResponses() {
        for session in [URLSession.plozzDefault, .plozzInteractive, .plozzPlaybackResolution] {
            XCTAssertEqual(session.configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
            XCTAssertNil(session.configuration.urlCache)
        }
    }
}

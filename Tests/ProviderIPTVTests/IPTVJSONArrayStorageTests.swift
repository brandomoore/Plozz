import Foundation
@testable import ProviderIPTV
import XCTest

final class IPTVJSONArrayStorageTests: XCTestCase {
    func testScalarTypesRemainDistinctIncludingNumbersAndBooleans() throws {
        let data = Data(#"[null,"1",true,false,0,1,-2,1.5,1e3,[],{"flag":true,"number":1}]"#.utf8)
        let values = try JSONDecoder().decode([IPTVValue].self, from: data)
        let types = values.map { value in
            switch value {
            case .null: "null"
            case .text: "text"
            case .boolean: "boolean"
            case .number: "number"
            case .array: "array"
            case .object: "object"
            }
        }
        XCTAssertEqual(types, ["null", "text", "boolean", "boolean", "number", "number", "number",
                               "number", "number", "array", "object"])
        XCTAssertEqual(values.map(\.text), [nil, "1", "1", "0", "0", "1", "-2", "1.5", "1000", nil, nil])
        guard case .boolean(true) = values.last?.object["flag"],
              case .number(1) = values.last?.object["number"] else {
            return XCTFail("Nested numeric and Boolean types must remain distinct")
        }
    }

    func testCopiedPartialRecordsHaveIndependentStorage() throws {
        var first = IPTVJSONArrayStream()
        try first.append(Data(#"[{"name":"prefix"#.utf8)) { _ in XCTFail("Record is incomplete") }
        var second = first
        var left: [Data] = []
        var right: [Data] = []
        try first.append(Data(#"-one"}]"#.utf8)) { left.append($0) }
        try second.append(Data(#"-two"}]"#.utf8)) { right.append($0) }
        try first.finish()
        try second.finish()
        XCTAssertEqual(left, [Data(#"{"name":"prefix-one"}"#.utf8)])
        XCTAssertEqual(right, [Data(#"{"name":"prefix-two"}"#.utf8)])
    }

    func testConsumedRecordsRemainStableAcrossChunkBoundariesAndNonzeroDataIndices() throws {
        let objects = [#"{"id":1,"name":"Café \"quoted\" \\ tail"}"#, #"{"id":2,"nested":[{},[1,2]]}"#]
        let payload = Data(("[" + objects.joined(separator: ",") + "]").utf8)
        for chunkSize in [1, 2, 7, payload.count] {
            var stream = IPTVJSONArrayStream()
            var records: [Data] = []
            for start in stride(from: 0, to: payload.count, by: chunkSize) {
                var padded = Data("padding".utf8)
                padded.append(payload.subdata(in: start..<min(start + chunkSize, payload.count)))
                let slice = padded.dropFirst(7)
                XCTAssertEqual(slice.startIndex, 7)
                try stream.append(slice) { records.append($0) }
            }
            try stream.finish()
            XCTAssertEqual(records, objects.map { Data($0.utf8) })
        }
    }

    func testRecordLimitAcceptsExactBoundaryAndRejectsOneExtraByte() throws {
        let limit = 8 * 1_024 * 1_024
        for extra in [0, 1] {
            let object = Data((#"{"x":""# + String(repeating: "x", count: limit - 8 + extra) + #""}"#).utf8)
            XCTAssertEqual(object.count, limit + extra)
            var stream = IPTVJSONArrayStream()
            var records = 0
            try stream.append(Data("[".utf8)) { _ in XCTFail("No record yet") }
            do {
                for start in stride(from: 0, to: object.count, by: 65_537) {
                    try stream.append(object.subdata(in: start..<min(start + 65_537, object.count))) { value in
                        XCTAssertEqual(value.count, limit)
                        records += 1
                    }
                }
                try stream.append(Data("]".utf8)) { _ in XCTFail("No extra record") }
                try stream.finish()
                XCTAssertEqual(extra, 0)
                XCTAssertEqual(records, 1)
            } catch {
                XCTAssertEqual(extra, 1)
                XCTAssertEqual(error as? IPTVError, .oversizedRecord)
                XCTAssertEqual(records, 0)
            }
        }
    }
}

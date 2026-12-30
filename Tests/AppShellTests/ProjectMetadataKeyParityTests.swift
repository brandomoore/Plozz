import XCTest

final class ProjectMetadataKeyParityTests: XCTestCase {
    private func substitutedInfoKeys(in yaml: String, target: String) throws -> Set<String> {
        let lines = yaml.components(separatedBy: "\n")
        guard let targetsSection = lines.firstIndex(of: "targets:") else {
            throw XCTSkip("project.yml has no targets: section")
        }
        guard let start = lines[targetsSection...].firstIndex(of: "  \(target):") else {
            throw XCTSkip("target \(target) not found in project.yml")
        }
        let rest = lines[(start + 1)...]
        let end = rest.firstIndex(where: { line in
            guard let first = line.first, first == " " else { return !line.isEmpty }
            return line.hasPrefix("  ") && !line.hasPrefix("   ") && line.hasSuffix(":")
        }) ?? lines.endIndex

        guard let info = lines[start..<end].firstIndex(of: "    info:"),
              let properties = lines[info..<end].firstIndex(of: "      properties:") else {
            XCTFail("No info.properties block for \(target)")
            return []
        }
        var keys: Set<String> = []
        for line in lines[(properties + 1)..<end] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard line.hasPrefix("        ") else { break }
            guard !line.hasPrefix("         ") else { continue }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let name = String(trimmed[trimmed.startIndex..<colon])
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("\"$("), value.hasSuffix(")\"") else { continue }
            keys.insert(name)
        }
        return keys
    }

    private func projectYAML() throws -> String {
        var dir = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 {
            dir.deleteLastPathComponent()
            let candidate = dir.appendingPathComponent("project.yml")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return try String(contentsOf: candidate, encoding: .utf8)
            }
        }
        throw XCTSkip("project.yml not reachable from \(#filePath)")
    }

    func testTheAppleTVAndIOSTargetsShipTheSameSubstitutedInfoKeys() throws {
        let yaml = try projectYAML()
        let tvOS = try substitutedInfoKeys(in: yaml, target: "Plozz")
        let iOS = try substitutedInfoKeys(in: yaml, target: "PlozziOS")
        XCTAssertFalse(tvOS.isEmpty, "parsed no keys — the parser has drifted from project.yml")

        let missingOnIOS = tvOS.subtracting(iOS).sorted()
        let missingOnTVOS = iOS.subtracting(tvOS).sorted()
        XCTAssertEqual(missingOnIOS, [], "Info.plist keys present on tvOS but missing on iOS")
        XCTAssertEqual(missingOnTVOS, [], "Info.plist keys present on iOS but missing on tvOS")
    }

    func testMDBListRegistrationsAreInTheAppPlistsNotJustBuildSettings() throws {
        let yaml = try projectYAML()
        for target in ["Plozz", "PlozziOS", "PlozzMac"] {
            let keys = try substitutedInfoKeys(in: yaml, target: target)
            XCTAssertTrue(keys.isSuperset(of: ["MDBListDeviceClientID", "MDBListPKCEClientID"]), target)
        }
    }

    func testAppTargetsCarryTheMovieCapableProviderKeys() throws {
        let yaml = try projectYAML()
        for target in ["Plozz", "PlozziOS", "PlozzMac"] {
            let keys = try substitutedInfoKeys(in: yaml, target: target)
            XCTAssertTrue(keys.contains("TVDBAPIKey"), "\(target) is missing TVDBAPIKey")
            XCTAssertTrue(keys.contains("TMDBBearerToken"), "\(target) is missing TMDBBearerToken")
            XCTAssertTrue(keys.contains("OMDBAPIKey"), "\(target) is missing OMDBAPIKey")
        }
    }
}

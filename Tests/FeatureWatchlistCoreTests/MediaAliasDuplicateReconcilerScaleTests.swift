@testable import CoreModels
@testable import FeatureWatchlistCore
import XCTest

final class MediaAliasDuplicateReconcilerScaleTests: XCTestCase {
    private func referenceReconcile(
        _ input: [MediaAliasID: MediaAliasRecord]
    ) -> [MediaAliasID: MediaAliasRecord] {
        var records = input.mapValues { record -> MediaAliasRecord in
            var canonical = record.canonicalized()
            canonical.redirectTarget = nil
            return canonical
        }
        let ordered = records.values.sorted(by: MediaAliasDuplicateReconciler.wins)
        var clusters: [[MediaAliasID]] = []

        for record in ordered {
            let compatibleCluster = clusters.firstIndex { cluster in
                let members = cluster.compactMap { records[$0] }
                return members.contains {
                    MediaAliasDuplicateReconciler.sharesIdentityEvidence(record, $0)
                } && members.allSatisfy {
                    MediaAliasDuplicateReconciler.areCompatible(record, $0)
                }
            }
            if let compatibleCluster {
                clusters[compatibleCluster].append(record.id)
            } else {
                clusters.append([record.id])
            }
        }

        for cluster in clusters where cluster.count > 1 {
            guard let winnerID = cluster.compactMap({ records[$0] })
                .sorted(by: MediaAliasDuplicateReconciler.wins)
                .first?
                .id else { continue }
            for loserID in cluster where loserID != winnerID {
                records[loserID]?.redirectTarget = winnerID
                records[loserID]?.canonicalize()
            }
        }
        return records
    }

    private func corpus(titles: Int, seed: UInt64) -> [MediaAliasID: MediaAliasRecord] {
        var rng = SeededGenerator(seed: seed)
        var result: [MediaAliasID: MediaAliasRecord] = [:]
        var createdAt: TimeInterval = 1_600_000_000

        for index in 0..<titles {
            let kind: MediaItemKind = index.isMultiple(of: 3) ? .series : .movie
            let title = "Title \(index)"
            let year = 1970 + (index % 55)
            let copies = 1 + Int(rng.next() % 3)

            for copy in 0..<copies {
                createdAt += 1
                var strong: [MediaAliasStrongEvidence] = []
                switch rng.next() % 4 {
                case 0:
                    strong = [
                        MediaAliasStrongEvidence(
                            kind: kind, namespace: .tmdb, value: "t\(index)"
                        )!
                    ]
                case 1:
                    strong = [
                        MediaAliasStrongEvidence(
                            kind: kind, namespace: .imdb, value: "tt\(index)\(copy)"
                        )!
                    ]
                default:
                    break
                }
                let record = MediaAliasRecord(
                    id: MediaAliasID(UUID()),
                    kind: kind,
                    createdAt: Date(timeIntervalSince1970: createdAt),
                    strongEvidence: strong,
                    weakEvidence: [
                        MediaAliasWeakEvidence(kind: kind, title: title, year: year)!
                    ]
                )!
                result[record.id] = record
            }
        }
        return result
    }

    func testIndexedClusteringMatchesTheOriginalScan() {
        for seed in UInt64(1)...5 {
            let input = corpus(titles: 120, seed: seed)
            let expected = referenceReconcile(input)
            let actual = MediaAliasDuplicateReconciler.reconcile(input)

            XCTAssertEqual(
                actual.count,
                expected.count,
                "seed \(seed): record count must be unchanged"
            )
            for (id, expectedRecord) in expected {
                XCTAssertEqual(
                    actual[id]?.redirectTarget,
                    expectedRecord.redirectTarget,
                    "seed \(seed): \(id) must collapse to the same winner as the scan"
                )
                XCTAssertEqual(
                    actual[id],
                    expectedRecord,
                    "seed \(seed): \(id) must be byte-identical to the scan's output"
                )
            }
        }
    }

    func testReconcileStaysFastAtLedgerScale() {
        let input = corpus(titles: 1_500, seed: 99)
        XCTAssertGreaterThan(input.count, 1_500)

        let started = Date()
        _ = MediaAliasDuplicateReconciler.reconcile(input)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertLessThan(
            elapsed,
            2.0,
            "Reconciling \(input.count) records took \(elapsed)s — the watchlist press waits on this."
        )
    }

    private struct SeededGenerator: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) { state = seed &* 2_862_933_555_777_941_757 &+ 3_037_000_493 }

        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
    }
}

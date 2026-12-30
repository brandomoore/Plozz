import CoreModels
import Foundation

public enum MediaAliasDuplicateReconciler {
    public static func reconcile(
        _ input: [MediaAliasID: MediaAliasRecord]
    ) -> [MediaAliasID: MediaAliasRecord] {
        var records = input.mapValues { record -> MediaAliasRecord in
            var canonical = record.canonicalized()
            canonical.redirectTarget = nil
            return canonical
        }
        let ordered = records.values.sorted(by: wins)
        var clusters: [[MediaAliasID]] = []
        var members: [[MediaAliasRecord]] = []

        var clustersByStrong: [MediaAliasStrongEvidence: Set<Int>] = [:]
        var clustersByWeak: [MediaAliasWeakEvidence: Set<Int>] = [:]
        var clustersByWeakWithoutStrong: [MediaAliasWeakEvidence: Set<Int>] = [:]

        for record in ordered {
            var candidates: Set<Int> = []
            if record.strongEvidence.isEmpty {
                for weak in record.weakEvidence {
                    if let found = clustersByWeak[weak] { candidates.formUnion(found) }
                }
            } else {
                for strong in record.strongEvidence {
                    if let found = clustersByStrong[strong] { candidates.formUnion(found) }
                }
                for weak in record.weakEvidence {
                    if let found = clustersByWeakWithoutStrong[weak] {
                        candidates.formUnion(found)
                    }
                }
            }

            var joined: Int?
            for index in candidates.sorted() {
                let existing = members[index]
                if existing.contains(where: { sharesIdentityEvidence(record, $0) }),
                   existing.allSatisfy({ areCompatible(record, $0) }) {
                    joined = index
                    break
                }
            }

            let target: Int
            if let joined {
                clusters[joined].append(record.id)
                members[joined].append(record)
                target = joined
            } else {
                clusters.append([record.id])
                members.append([record])
                target = clusters.count - 1
            }

            for strong in record.strongEvidence {
                clustersByStrong[strong, default: []].insert(target)
            }
            for weak in record.weakEvidence {
                clustersByWeak[weak, default: []].insert(target)
                if record.strongEvidence.isEmpty {
                    clustersByWeakWithoutStrong[weak, default: []].insert(target)
                }
            }
        }

        for cluster in clusters where cluster.count > 1 {
            guard let winnerID = cluster.compactMap({ records[$0] })
                .sorted(by: wins)
                .first?
                .id else {
                continue
            }
            for loserID in cluster where loserID != winnerID {
                records[loserID]?.redirectTarget = winnerID
                records[loserID]?.canonicalize()
            }
        }
        return records
    }

    /// IDs in different namespaces do not conflict, but matching title and year alone cannot
    /// link two records that both have strong IDs.
    static func sharesIdentityEvidence(
        _ lhs: MediaAliasRecord,
        _ rhs: MediaAliasRecord
    ) -> Bool {
        if !Set(lhs.strongEvidence).isDisjoint(with: rhs.strongEvidence) { return true }
        guard lhs.strongEvidence.isEmpty || rhs.strongEvidence.isEmpty else {
            return false
        }
        return !Set(lhs.weakEvidence).isDisjoint(with: rhs.weakEvidence)
    }

    static func areCompatible(
        _ lhs: MediaAliasRecord,
        _ rhs: MediaAliasRecord
    ) -> Bool {
        lhs.kind == rhs.kind
            && !MediaAliasResolver.strongEvidenceConflicts(
                lhs.strongEvidence,
                rhs.strongEvidence
            )
    }

    static func wins(_ lhs: MediaAliasRecord, _ rhs: MediaAliasRecord) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }
        return lhs.id < rhs.id
    }
}

import Foundation

struct CatalogArtworkDirectoryScope {
    static let predicate = "(metadata_root=? OR (rel_path>=? AND rel_path<?))"
    let directory: String

    // Under SQLite binary collation, `0` immediately follows `/`, giving an exclusive upper
    // bound for this directory prefix without LIKE wildcard or case rules.
    var bindings: [String] { [directory, directory + "/", directory + "0"] }
}

import CoreModels
import CoreUI
import UIKit

/// Original, local poster art keeps rendered search comparisons independent of a server.
@MainActor
enum SearchFixtureCatalog {
    static let items: [MediaItem] = {
        let rows: [(MediaItem, UIColor, UIColor)] = [
            (MediaItem(id: "series", title: "War", kind: .series, productionYear: 2020),
             .init(red: 0.13, green: 0.28, blue: 0.34, alpha: 1), .systemTeal),
            (MediaItem(id: "movie", title: "War", kind: .movie, productionYear: 2019),
             .init(red: 0.36, green: 0.12, blue: 0.12, alpha: 1), .systemOrange),
            (MediaItem(id: "episode", title: "War Room", kind: .episode,
                       parentTitle: "The Show", seasonNumber: 3, episodeNumber: 2),
             .init(red: 0.18, green: 0.17, blue: 0.35, alpha: 1), .systemIndigo)
        ]
        return posters(rows)
    }()

    static func posters(_ rows: [(MediaItem, UIColor, UIColor)]) -> [MediaItem] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 360), format: format)
        return rows.enumerated().map { offset, row in
            let index = offset % 3
            var (item, base, accent) = row
            let url = URL(string: "https://search-fixture.invalid/posters/\(item.id).jpg")!
            let data = renderer.jpegData(withCompressionQuality: 0.92) { ctx in
                base.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 360))
                accent.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 24 + 41 * index, y: 50 + 14 * index, width: 94, height: 94))
                for layer in 0..<3 {
                    UIColor.black.withAlphaComponent(0.2 + 0.1 * CGFloat(layer)).setFill()
                    let ridge = UIBezierPath()
                    ridge.move(to: CGPoint(x: -10, y: 125 + 35 * layer))
                    ridge.addLine(to: CGPoint(x: 175 - 33 * index, y: 95 + 41 * layer))
                    ridge.addLine(to: CGPoint(x: 245, y: 165 + 25 * layer))
                    ridge.addLine(to: CGPoint(x: 245, y: 360))
                    ridge.addLine(to: CGPoint(x: -10, y: 360))
                    ridge.close()
                    ridge.fill()
                }
                (item.title.uppercased() as NSString).draw(at: CGPoint(x: 12, y: 292), withAttributes: [
                    .font: UIFont.systemFont(ofSize: min(41, 295 / CGFloat(max(1, item.title.count))), weight: .heavy),
                    .foregroundColor: UIColor.white
                ])
            }
            guard let cache = ArtworkSession.shared.configuration.urlCache else {
                preconditionFailure("Search fixture requires its isolated artwork cache")
            }
            for variant in ArtworkImageVariant.allCases {
                let reference = variant.requestURL(for: url)
                let response = HTTPURLResponse(url: reference, statusCode: 200, httpVersion: nil,
                                               headerFields: ["Content-Type": "image/jpeg", "Cache-Control": "max-age=3600"])!
                cache.storeCachedResponse(.init(response: response, data: data), for: URLRequest(url: reference))
            }
            item.posterURL = url
            item.allowsTitleBasedMetadataMatching = false
            return item
        }
    }
}

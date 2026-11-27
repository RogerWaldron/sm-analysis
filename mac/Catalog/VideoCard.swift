import AVFoundation
import ImageIO
import SwiftUI

private func localPreview(image: String?, movie: String?) async -> CGImage? {
    if let image, let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: image) as CFURL, nil) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 600
        ]
        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumbnail
        }
    }
    guard !Task.isCancelled, let movie else { return nil }
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: movie)))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 600, height: 600)
    return try? await generator.image(at: .zero).image
}

struct VideoCard: View {
    let video: Video
    var selected: Bool
    var saveAvailable: Bool?
    var select: () -> Void
    @State private var cover: CGImage?

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(.black.opacity(0.85))
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay {
                        if let cover {
                            Image(decorative: cover, scale: 1).resizable().scaledToFit()
                        } else if let raw = video.thumbnailUrl, let url = URL(string: raw), url.scheme == "https" {
                            AsyncImage(url: url) { phase in
                                if let image = phase.image { image.resizable().scaledToFit() } else { placeholder }
                            }
                        } else {
                            placeholder
                        }
                    }.clipped()
                VStack(alignment: .leading, spacing: 6) {
                    Text(video.name).font(.headline).lineLimit(1)
                    if !video.hashtags.isEmpty {
                        Text(video.hashtags.map { "#" + $0 }.joined(separator: " "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    HStack(spacing: 12) {
                        metric("Likes", "heart", video.likes)
                        metric("Comments", "bubble.left", video.comments)
                        metric("Shares", "arrowshape.turn.up.right", video.shares)
                    }
                    Label(video.downloaded ? "Downloaded" : (saveAvailable == false ? "Save unavailable" : "Not downloaded"),
                          systemImage: video.downloaded ? "checkmark.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(video.downloaded ? Color.green : .secondary)
                }.padding(.horizontal, 10).padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25), lineWidth: selected ? 3 : 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: [video.thumbnailPath, video.downloaded ? video.moviePath : nil, String(video.checkedAt)]) {
            cover = nil
            let image = await localPreview(image: video.thumbnailPath, movie: video.downloaded ? video.moviePath : nil)
            if !Task.isCancelled { cover = image }
        }
    }

    private var placeholder: some View {
        Label("No preview", systemImage: "film").font(.caption).foregroundStyle(.white.opacity(0.7))
    }

    private func metric(_ name: String, _ symbol: String, _ count: Int?) -> some View {
        Label(count.map { $0.formatted(.number.notation(.compactName)) } ?? "—", systemImage: symbol)
            .font(.caption.monospacedDigit()).help("\(name): \(count.map(String.init) ?? "Unavailable")")
            .accessibilityLabel("\(name): \(count.map(String.init) ?? "Unavailable")")
    }
}

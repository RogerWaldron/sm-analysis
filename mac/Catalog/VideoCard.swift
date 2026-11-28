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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let video: Video
    var selected: Bool
    var saveAvailable: Bool?
    var select: () -> Void
    @State private var cover: CGImage?

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle()
                    .fill(SwissColor.surfaceMuted)
                    .aspectRatio(5 / 4, contentMode: .fit)
                    .overlay {
                        if let cover {
                            Image(decorative: cover, scale: 1)
                                .resizable()
                                .scaledToFill()
                                .transition(.opacity)
                        } else if let raw = video.thumbnailUrl, let url = URL(string: raw), url.scheme == "https" {
                            AsyncImage(url: url, transaction: Transaction(animation: reduceMotion ? SwissMotion.reducedFade : SwissMotion.state)) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFill()
                                        .transition(.opacity)
                                } else {
                                    placeholder
                                }
                            }
                        } else {
                            placeholder
                        }
                    }
                    .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: cover != nil)
                    .clipped()

                SwissHairline()

                VStack(alignment: .leading, spacing: 6) {
                    Text(video.name)
                        .font(SwissFont.bodyStrong)
                        .foregroundStyle(SwissColor.ink)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text("@\(video.handle)")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .lineLimit(1)
                        Spacer()
                        Text(video.platform == .youtube ? (video.isYouTubeShort ? "YT SH" : "YT") : video.platform.shortBadge)
                            .font(SwissFont.kicker)
                            .foregroundStyle(SwissColor.inkTertiary)
                        if video.favorite {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(SwissColor.accent)
                        }
                    }

                    SwissHairline()

                    HStack(spacing: 10) {
                        stat(label: "V", count: video.views)
                        stat(label: "L", count: video.likes)
                        stat(label: "C", count: video.comments)
                        Spacer()
                        HStack(spacing: 4) {
                            Rectangle()
                                .fill(video.downloaded ? SwissColor.positive : (saveAvailable == false ? SwissColor.inkTertiary : SwissColor.hairline))
                                .frame(width: 6, height: 6)
                            Text(video.downloaded ? "SAVED" : (saveAvailable == false ? "N/A" : "REMOTE"))
                                .font(SwissFont.kicker)
                                .foregroundStyle(video.downloaded ? SwissColor.positive : SwissColor.inkTertiary)
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SwissColor.surface)
        }
        .buttonStyle(SwissCardButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: [video.thumbnailPath, video.downloaded ? video.moviePath : nil, String(video.checkedAt)]) {
            cover = nil
            let image = await localPreview(image: video.thumbnailPath, movie: video.downloaded ? video.moviePath : nil)
            if !Task.isCancelled { cover = image }
        }
    }

    private var placeholder: some View {
        SwissKicker("NO PREVIEW", color: SwissColor.inkTertiary)
    }

    private func stat(label: String, count: Int?) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(SwissFont.kicker)
                .foregroundStyle(SwissColor.inkTertiary)
            Text(count.map { SwissNumber.compact($0) } ?? "—")
                .font(SwissFont.microTabular)
                .foregroundStyle(count != nil ? SwissColor.ink : SwissColor.inkTertiary)
        }
        .accessibilityLabel("\(label): \(count.map(String.init) ?? "Unavailable")")
    }
}

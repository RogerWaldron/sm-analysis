import AVFoundation
import AVKit
import SwiftUI

struct InlineVideoPreview: View {
    let moviePath: String
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.black)
                .aspectRatio(4 / 3, contentMode: .fit)
            if let player {
                VideoPlayer(player: player)
                    .aspectRatio(4 / 3, contentMode: .fit)
            }
        }
        .overlay {
            Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1)
        }
        .onAppear { loadPlayer() }
        .onChange(of: moviePath) { _, _ in loadPlayer() }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func loadPlayer() {
        player?.pause()
        let url = URL(fileURLWithPath: moviePath)
        guard FileManager.default.fileExists(atPath: moviePath) else {
            player = nil
            return
        }
        player = AVPlayer(url: url)
    }
}

import Foundation

@main struct PlaylistTool {
  static func main() async {
    do {
      let args = Array(CommandLine.arguments.dropFirst())
      guard args.count >= 2 else { throw PlaylistError("Missing playlist command or argument.") }
      let data: Data
      switch (args[0], args.count) {
      case ("list", 2): data = try await JSONEncoder().encode(TikTokPlaylist(args[1]).list())
      case ("prepare", 5):
        let client = try TikTokPlaylist(args[1])
        let directory = URL(fileURLWithPath: args[4])
        data = try await JSONEncoder().encode(
          client.prepare(post: args[2], cursor: args[3], directory: directory))
      case ("verify", 2):
        try await verifyMovie(URL(fileURLWithPath: args[1]))
        data = Data("null".utf8)
      default: throw PlaylistError("Unrecognized playlist command.")
      }
      FileHandle.standardOutput.write(data)
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
}

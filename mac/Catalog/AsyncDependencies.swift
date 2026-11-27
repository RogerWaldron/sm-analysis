import Foundation

/// Injectable HTTP transport closure so scrapers and API clients can be tested without live network calls.
typealias HTTPDataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

/// Injectable CLI subprocess runner so `CatalogClient` can be tested without spawning `sm-analysis`.
typealias CLICommandRunner = @Sendable ([String]) async throws -> Data

enum DefaultAsyncDependencies {
    static let httpLoader: HTTPDataLoader = { request in
        try await URLSession.shared.data(for: request)
    }

    static let cliRunner: CLICommandRunner = { arguments in
        try await CatalogTool.run(arguments)
    }
}

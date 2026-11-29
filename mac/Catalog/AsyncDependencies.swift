import Foundation

/// Injectable HTTP transport closure so scrapers and API clients can be tested without live network calls.
typealias HTTPDataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

/// Injectable CLI subprocess runner so `CatalogClient` can be tested without spawning `sm-analysis`.
typealias CLICommandRunner = @Sendable ([String]) async throws -> Data

enum DefaultAsyncDependencies {
    private static let researchSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    private final class CookieRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            // A redirected public response cannot be attributed to the original signed-in request.
            if task.originalRequest?.value(forHTTPHeaderField: "Cookie") != nil {
                completionHandler(nil)
                return
            }
            var redirected = request
            redirected.setValue(nil, forHTTPHeaderField: "Cookie")
            completionHandler(redirected)
        }
    }

    static let httpLoader: HTTPDataLoader = { request in
        try await researchSession.data(for: request, delegate: CookieRedirectDelegate())
    }

    static let cliRunner: CLICommandRunner = { arguments in
        try await CatalogTool.run(arguments)
    }
}

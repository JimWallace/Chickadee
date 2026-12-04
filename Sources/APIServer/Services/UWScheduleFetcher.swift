// APIServer/Services/UWScheduleFetcher.swift
//
// Fetches one UW Schedule of Classes page (docs/lab-groups.md, "Lab times").
// The host sends an incomplete certificate chain, so this client adds the
// missing intermediate (`UWScheduleTrustAnchor`) to the system trust roots.
// Verification stays on: full chain and host name.
//
// The client runs on NIOPosix, so NIOSSL verifies the chain on macOS and on
// Linux alike. AsyncHTTPClient's default event loop on macOS is Network.framework,
// which ignores additional trust roots. The client is made for one fetch and
// shut down after it, and it refuses any address on another host, so the
// extra trust root never applies to a request elsewhere. It goes through the
// deployment's outbound proxy when one is set, as the shared client does
// (`OutboundHTTPClientSetup`), and it sets its own read timeout.

import AsyncHTTPClient
import Foundation
import Logging
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

enum UWScheduleFetcher {
    /// The largest page read; a course page is a few tens of kilobytes.
    static let maxBytes = 2 * 1024 * 1024
    private static let connectTimeout: TimeAmount = .seconds(10)
    private static let readTimeout: TimeAmount = .seconds(20)
    private static let overallTimeout: TimeAmount = .seconds(30)

    /// The page at `url`, which must be on the Schedule of Classes host,
    /// through `proxy` when the deployment sets one.
    static func fetch(url: String, proxy: OutboundProxyConfig?) async throws(UWScheduleError) -> String {
        guard url.hasPrefix("https://\(UWScheduleQuery.host)/") else {
            throw .fetchFailed("not a Schedule of Classes address")
        }
        let configuration: HTTPClient.Configuration
        do {
            configuration = try clientConfiguration(proxy: proxy)
        } catch {
            throw .fetchFailed("the bundled certificate could not be loaded")
        }
        // NIOPosix, not the macOS default (Network.framework), so that the
        // added trust root applies (see the header). This is NIO's own loop
        // group for AsyncHTTPClient, not Vapor's event-loop API, and Vapor 5
        // does not change it.
        let client = HTTPClient(
            eventLoopGroupProvider: .shared(MultiThreadedEventLoopGroup.singleton), configuration: configuration)
        let result: Result<String, UWScheduleError>
        do {
            result = .success(try await performFetch(client, url: url))
        } catch let error as UWScheduleError {
            result = .failure(error)
        } catch {
            result = .failure(.fetchFailed(String(describing: error)))
        }
        try? await client.shutdown()
        return try result.get()
    }

    /// No redirects, the timeouts, the bundled intermediate added to the
    /// system's trust roots, and the outbound proxy when one is set.
    static func clientConfiguration(proxy: OutboundProxyConfig?) throws -> HTTPClient.Configuration {
        var tls = TLSConfiguration.makeClientConfiguration()
        let anchor = try NIOSSLCertificate(bytes: Array(UWScheduleTrustAnchor.pem.utf8), format: .pem)
        tls.additionalTrustRoots = [.certificates([anchor])]
        var configuration = HTTPClient.Configuration(
            tlsConfiguration: tls,
            redirectConfiguration: .disallow,
            timeout: .init(connect: connectTimeout, read: readTimeout))
        if let proxy { configuration.proxy = .server(host: proxy.host, port: proxy.port) }
        return configuration
    }

    private static func performFetch(_ client: HTTPClient, url: String) async throws -> String {
        var request = HTTPClientRequest(url: url)
        request.method = .GET
        let response = try await client.execute(request, timeout: overallTimeout)
        guard response.status == .ok else {
            throw UWScheduleError.fetchFailed("HTTP \(response.status.code)")
        }
        let buffer: ByteBuffer
        do {
            buffer = try await response.body.collect(upTo: maxBytes)
        } catch {
            throw UWScheduleError.fetchFailed("the page is larger than \(maxBytes / 1024 / 1024) MB")
        }
        let bytes = Data(buffer.readableBytesView)
        // The page declares no character set. It is ASCII in practice; Latin-1
        // reads any byte, so an odd one cannot fail the whole page.
        return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) ?? ""
    }
}

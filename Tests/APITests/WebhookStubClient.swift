// Tests/APITests/WebhookStubClient.swift
//
// A `Client` stub for the alert webhook, shared by the admin route tests and
// the health alert monitor tests.

import NIOConcurrencyHelpers
import NIOCore
import Vapor

/// A `Client` stub for the alert webhook. It answers every request with
/// `status` and keeps each request, so a test sees that a dispatch happened,
/// and what it sent, without the network.
struct WebhookStubClient: Client {
    let eventLoop: any EventLoop
    let status: HTTPStatus
    let requests: NIOLockedValueBox<[ClientRequest]>

    func delegating(to eventLoop: any EventLoop) -> any Client {
        WebhookStubClient(eventLoop: eventLoop, status: status, requests: requests)
    }

    func send(_ request: ClientRequest) -> EventLoopFuture<ClientResponse> {
        requests.withLockedValue { $0.append(request) }
        return eventLoop.makeSucceededFuture(ClientResponse(status: status))
    }
}

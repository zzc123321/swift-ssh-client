//
//  Copyright © 2026 Zhang Zhichao. All rights reserved.
//  This software is provided "as is", without warranty of any kind.
//
//  =============================================================
//
import Foundation
import NIOCore
import NIOEmbedded
@testable import SSHClient
import XCTest

final class SFTPClientStateMachineTests: XCTestCase {
    func testDisconnectingIgnoresLateInboundMessages() throws {
        let eventLoop = EmbeddedEventLoop()
        let channel = EmbeddedChannel(loop: eventLoop)
        var machine = SFTPClientStateMachine()
        let startPromise = eventLoop.makePromise(of: Void.self)
        let endPromise = eventLoop.makePromise(of: Void.self)

        _ = machine.handle(.start(channel, startPromise))
        _ = machine.handle(.inboundMessage(.version(.init(version: .v3, extensionData: []))))
        _ = machine.handle(.requestDisconnection(endPromise))

        let action = machine.handle(
            .inboundMessage(
                .status(
                    .init(
                        requestId: 99,
                        payload: .init(errorCode: .ok, message: "", languageTag: "")
                    )
                )
            )
        )

        if case .none = action {
            XCTAssertTrue(true)
        } else {
            XCTFail("Expected late inbound message to be ignored while disconnecting.")
        }

        _ = machine.handle(.disconnected)
        XCTAssertNoThrow(try startPromise.futureResult.wait())
        XCTAssertNoThrow(try endPromise.futureResult.wait())
    }

    func testDisconnectingRejectsNewRequestsWithConnectionClosed() throws {
        let eventLoop = EmbeddedEventLoop()
        let channel = EmbeddedChannel(loop: eventLoop)
        var machine = SFTPClientStateMachine()
        let startPromise = eventLoop.makePromise(of: Void.self)
        let endPromise = eventLoop.makePromise(of: Void.self)
        let responsePromise = eventLoop.makePromise(of: SFTPResponse.self)
        let request = SFTPMessage.Remove(requestId: 7, filename: "/tmp/test")

        _ = machine.handle(.start(channel, startPromise))
        _ = machine.handle(.inboundMessage(.version(.init(version: .v3, extensionData: []))))
        _ = machine.handle(.requestDisconnection(endPromise))
        _ = machine.handle(.requestMessage(.remove(request), responsePromise))

        XCTAssertThrowsError(try responsePromise.futureResult.wait()) { error in
            guard case SFTPError.connectionClosed = error else {
                return XCTFail("Expected connectionClosed, got \(error)")
            }
        }

        _ = machine.handle(.disconnected)
        XCTAssertNoThrow(try startPromise.futureResult.wait())
        XCTAssertNoThrow(try endPromise.futureResult.wait())
    }
}

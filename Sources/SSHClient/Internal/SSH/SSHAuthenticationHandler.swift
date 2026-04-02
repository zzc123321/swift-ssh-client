//
//  Copyright © 2026 Zhang Zhichao. All rights reserved.
//  This software is provided "as is", without warranty of any kind.
//
//  =============================================================
//

import Foundation
import NIO
import NIOSSH

final class BuiltInSSHAuthenticationFailureState {
    var lastError: BuiltInSSHAuthenticationValidator.AuthenticationError?
}

final class BuiltInSSHAuthenticationValidator: NIOSSHClientUserAuthenticationDelegate {
    enum AuthenticationError: Error {
        case unavailableMethod
        case exhaustedCredentials
    }

    let authentication: SSHAuthentication
    private let failureState: BuiltInSSHAuthenticationFailureState
    private var hasSubmittedBuiltInOffer = false

    init(authentication: SSHAuthentication, failureState: BuiltInSSHAuthenticationFailureState = BuiltInSSHAuthenticationFailureState()) {
        self.authentication = authentication
        self.failureState = failureState
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        switch authentication.method.implementation {
        case .none:
            guard hasSubmittedBuiltInOffer == false else {
                failureState.lastError = .exhaustedCredentials
                nextChallengePromise.fail(AuthenticationError.exhaustedCredentials)
                return
            }
            hasSubmittedBuiltInOffer = true
            nextChallengePromise.succeed(
                NIOSSHUserAuthenticationOffer(
                    username: authentication.username,
                    serviceName: "",
                    offer: .none
                )
            )
        case .password(let password):
            guard hasSubmittedBuiltInOffer == false else {
                failureState.lastError = .exhaustedCredentials
                nextChallengePromise.fail(AuthenticationError.exhaustedCredentials)
                return
            }
            guard availableMethods.contains(.password) else {
                failureState.lastError = .unavailableMethod
                nextChallengePromise.fail(AuthenticationError.unavailableMethod)
                return
            }
            hasSubmittedBuiltInOffer = true
            nextChallengePromise.succeed(
                NIOSSHUserAuthenticationOffer(
                    username: authentication.username,
                    serviceName: "",
                    offer: .password(
                        NIOSSHUserAuthenticationOffer.Offer.Password(
                            password: password.password
                        )
                    )
                )
            )
        case .custom(let delegate):
            delegate.nextAuthenticationType(availableMethods: availableMethods, nextChallengePromise: nextChallengePromise)
        }
    }
}

struct BuiltInSSHClientServerAuthenticationValidator: NIOSSHClientServerAuthenticationDelegate {
    let validation: SSHAuthentication.HostKeyValidation

    func validateHostKey(hostKey: NIOSSHPublicKey,
                         validationCompletePromise: EventLoopPromise<Void>) {
        switch validation.implementation {
        case .acceptAll:
            validationCompletePromise.succeed(())
        case .custom(let delegate):
            delegate.validateHostKey(hostKey: hostKey, validationCompletePromise: validationCompletePromise)
        }
    }
}

class SSHAuthenticationHandler: ChannelInboundHandler {
    enum AuthenticationError: Error {
        case timeout
        case endedChannel
    }

    typealias InboundIn = Any

    private let promise: EventLoopPromise<Void>
    private let failureState: BuiltInSSHAuthenticationFailureState
    public var authenticated: EventLoopFuture<Void> {
        promise.futureResult
    }

    private let task: Scheduled<Void>

    init(eventLoop: EventLoop, timeout: TimeAmount, failureState: BuiltInSSHAuthenticationFailureState) {
        let promise = eventLoop.makePromise(of: Void.self)
        self.promise = promise
        self.failureState = failureState
        task = eventLoop.scheduleTask(in: timeout) {
            promise.fail(AuthenticationError.timeout)
        }
    }

    deinit {
        task.cancel()
        promise.fail(failureState.lastError ?? AuthenticationError.endedChannel)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent {
            promise.succeed(())
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        task.cancel()
        promise.fail(failureState.lastError ?? AuthenticationError.endedChannel)
        context.fireChannelInactive()
    }
}

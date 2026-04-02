//
//  Copyright © 2026 Zhang Zhichao. All rights reserved.
//  This software is provided "as is", without warranty of any kind.
//
//  =============================================================
//

import Foundation
@preconcurrency import NIO
@preconcurrency import NIOSSH
import NIOTransportServices

class IOSSHConnection {
    let authentication: SSHAuthentication
    let host: String
    let port: UInt16

    private var stateMachine: SSHConnectionStateMachine
    private let eventLoopGroup: EventLoopGroup

    var eventLoop: EventLoop {
        eventLoopGroup.any()
    }

    var state: SSHConnection.State {
        stateMachine.state
    }

    var stateUpdateHandler: ((SSHConnection.State) -> Void)?

    // MARK: - Life Cycle

    init(host: String,
         port: UInt16,
         authentication: SSHAuthentication,
         eventLoopGroup: EventLoopGroup) {
        self.host = host
        self.port = port
        self.authentication = authentication
        self.eventLoopGroup = eventLoopGroup
        stateMachine = SSHConnectionStateMachine()
    }

    // MARK: - Public

    func start(timeout: TimeInterval) -> Future<Void> {
        let promise = eventLoop.makePromise(of: Void.self)
        return eventLoop.submit {
            self.trigger(.requestConnection(timeout, promise))
        }
        .flatMap {
            promise.futureResult
        }
    }

    func cancel() -> Future<Void> {
        let promise = eventLoop.makePromise(of: Void.self)
        return eventLoop.submit {
            self.trigger(.requestDisconnection(promise))
        }
        .flatMap {
            promise.futureResult
        }
    }

    func start(_ session: SSHSessionStartingTask,
               timeout: TimeInterval) -> Future<Void> {
        let promise = eventLoop.makePromise(of: Void.self)
        return eventLoop.submit {
            self.trigger(.requestSession(session, timeout, promise))
        }
        .flatMap {
            promise.futureResult
        }
        .map {
            // TODO: Fix hack. We keep the session alive as long as the promise is running.
            session
        }
        .mapAsVoid()
    }

    // MARK: - Private

    private func trigger(_ event: SSHConnectionEvent) {
        let old = stateMachine.state
        let action = stateMachine.handle(event)
        let new = stateMachine.state
        if old != new {
            stateUpdateHandler?(new)
        }
        handle(action)
    }

    private func handle(_ action: SSHConnectionAction) {
        switch action {
        case .connect(let timeout):
            connect(timeout: timeout)
        case .disconnect(let channel):
            disconnect(channel: channel)
        case .requestSession(let channel, let session, let timeout, let promise):
            startSession(channel: channel, sessionTask: session, timeout: timeout, promise: promise)
        case .callPromise(let promise, let result):
            promise.end(result)
        case .none:
            break
        }
    }

    private func connect(timeout: TimeInterval) {
        let authFailureState = BuiltInSSHAuthenticationFailureState()
        var clientConfiguration = SSHClientConfiguration(
            userAuthDelegate: BuiltInSSHAuthenticationValidator(
                authentication: authentication,
                failureState: authFailureState
            ),
            serverAuthDelegate: BuiltInSSHClientServerAuthenticationValidator(
                validation: authentication.hostKeyValidation
            )
        )
        clientConfiguration.transportProtectionSchemes = []
        for scheme in authentication.transportProtection.schemes {
            switch scheme {
            case .aes128CTR:
                clientConfiguration.transportProtectionSchemes.append(
                    AES128CTRTransportProtection.self
                )
            case .bundled:
                clientConfiguration.transportProtectionSchemes.append(
                    contentsOf: Constants.bundledTransportProtectionSchemes
                )
            case .custom(let protection):
                clientConfiguration.transportProtectionSchemes.append(protection)
            }
        }
        let clientBootstrap: NIOClientTCPBootstrapProtocol
        #if canImport(Network)
        clientBootstrap = NIOTSConnectionBootstrap(group: eventLoopGroup)
            .channelOption(NIOTSChannelOptions.waitForActivity, value: false)
        #else
        clientBootstrap = ClientBootstrap(group: eventLoopGroup)
        #endif
        let installer = SSHBootstrapInstaller(
            clientConfiguration: clientConfiguration,
            eventLoop: self.eventLoop,
            timeout: timeout,
            authFailureState: authFailureState
        )
        let bootstrap = clientBootstrap.channelInitializer { channel in
            installer.install(on: channel)
        }
        .connectTimeout(.seconds(Int64(timeout)))
        .channelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR), value: 1)
        .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
        let channel = bootstrap.connect(host: host, port: Int(port))
            .flatMap { [weak self] channel -> EventLoopFuture<Channel> in
                self?.trigger(.connected(channel))
                return channel
                    .pipeline.handler(type: SSHAuthenticationHandler.self)
                    .flatMap {
                        $0.authenticated
                    }
                    .map { channel }
                    .flatMapError { error in
                        // Preserve the original authentication error even if the channel
                        // is already closing, otherwise wrong-password failures collapse
                        // into a generic close error and surface as `.unknown`.
                        channel
                            .close()
                            .recover { _ in }
                            .flatMapThrowing {
                                throw error
                            }
                    }
            }
        channel.whenSuccess { [weak self] channel in
            channel.closeFuture.whenComplete { _ in
                self?.trigger(.disconnected)
            }
            self?.trigger(.authenticated(channel))
        }
        channel.whenFailure { [weak self] error in
            self?.trigger(.connectionFailed(Self.mapConnectionFailure(error)))
        }
    }

    private func disconnect(channel: Channel) {
        channel.close(promise: nil)
    }

    private func startSession(channel: Channel,
                              sessionTask: SSHSessionStartingTask,
                              timeout: TimeInterval,
                              promise: Promise<Void>) {
        let session = sessionTask.session
        let createChannel = channel.eventLoop.makePromise(of: Channel.self)
        channel.eventLoop.scheduleTask(in: .seconds(Int64(timeout))) {
            createChannel.fail(SSHConnectionError.timeout)
        }
        let result = channel
            .pipeline
            .handler(type: NIOSSHHandler.self)
            .flatMap { handler in
                handler.createChannel(createChannel, channelType: .session, nil)
                return createChannel
                    .futureResult
                    .flatMap { channel in
                        sessionTask.didLaunchSession(channel)
                        let createSession = channel.eventLoop.makePromise(of: Void.self)
                        // TODO: We should only consider the remaining time, but that's ok
                        channel.eventLoop.scheduleTask(in: .seconds(Int64(timeout))) {
                            createSession.fail(SSHConnectionError.timeout)
                        }
                        session.start(
                            in: SSHSessionContext(
                                channel: channel,
                                promise: createSession
                            )
                        )
                        return createSession.futureResult
                    }
                    .flatMapError { error in
                        // we close the created channel and spread the error
                        channel
                            .close()
                            .flatMapThrowing {
                                throw error
                            }
                    }
            }
        result.whenComplete { result in
            sessionTask.didEnd(result)
        }
        promise.completeWith(result)
    }

    private static func mapConnectionFailure(_ error: Error) -> SSHConnectionError {
        if let sshError = error as? SSHConnectionError {
            return sshError
        }

        if let authError = error as? SSHAuthenticationHandler.AuthenticationError {
            switch authError {
            case .timeout:
                return .timeout
            case .endedChannel:
                return .networkUnavailable
            }
        }

        if error is BuiltInSSHAuthenticationValidator.AuthenticationError {
            return .authenticationFailed
        }

        if let ioError = error as? IOError {
            return mapErrno(ioError.errnoCode)
        }

        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return mapErrno(CInt(nsError.code))
        }
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorTimedOut:
                return .timeout
            case NSURLErrorCannotConnectToHost,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorNotConnectedToInternet,
                 NSURLErrorCannotFindHost:
                return .networkUnavailable
            default:
                break
            }
        }

        let description = String(describing: error).lowercased()
        if description.contains("timed out") {
            return .timeout
        }
        if description.contains("connection reset")
            || description.contains("econnreset")
        {
            return .connectionReset
        }
        if description.contains("connection refused")
            || description.contains("network is unreachable")
            || description.contains("no route to host")
            || description.contains("econnrefused")
        {
            return .networkUnavailable
        }
        if description.contains("authentication") || description.contains("userauth") {
            return .authenticationFailed
        }

        return .unknown
    }

    private static func mapErrno(_ errnoCode: CInt) -> SSHConnectionError {
        switch errnoCode {
        case ETIMEDOUT:
            return .timeout
        case ECONNRESET:
            return .connectionReset
        case ECONNREFUSED,
             ECONNABORTED,
             ENETDOWN,
             ENETUNREACH,
             EHOSTDOWN,
             EHOSTUNREACH,
             ENOTCONN,
             EPIPE:
            return .networkUnavailable
        case EACCES, EPERM:
            return .authenticationFailed
        default:
            return .unknown
        }
    }
}

private final class SSHBootstrapInstaller: @unchecked Sendable {
    private let clientConfiguration: SSHClientConfiguration
    private let eventLoop: EventLoop
    private let timeout: TimeInterval
    private let authFailureState: BuiltInSSHAuthenticationFailureState

    init(
        clientConfiguration: SSHClientConfiguration,
        eventLoop: EventLoop,
        timeout: TimeInterval,
        authFailureState: BuiltInSSHAuthenticationFailureState
    ) {
        self.clientConfiguration = clientConfiguration
        self.eventLoop = eventLoop
        self.timeout = timeout
        self.authFailureState = authFailureState
    }

    func install(on channel: Channel) -> EventLoopFuture<Void> {
        do {
            try channel.pipeline.syncOperations.addHandler(
                NIOSSHHandler(
                    role: .client(clientConfiguration),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: nil
                )
            )
            try channel.pipeline.syncOperations.addHandler(
                SSHAuthenticationHandler(
                    eventLoop: eventLoop,
                    timeout: .seconds(Int64(timeout)),
                    failureState: authFailureState
                )
            )
            try channel.pipeline.syncOperations.addHandler(NIOCloseOnErrorHandler())
            return channel.eventLoop.makeSucceededFuture(())
        } catch {
            return channel.eventLoop.makeFailedFuture(error)
        }
    }
}

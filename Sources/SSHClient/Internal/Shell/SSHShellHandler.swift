//
//  Copyright © 2026 Zhang Zhichao. All rights reserved.
//  This software is provided "as is", without warranty of any kind.
//
//  =============================================================
//

import Foundation
import NIO
import NIOSSH

class StartShellHandler: ChannelInboundHandler {
    enum StartShellError: Error {
        case endedChannel
    }

    typealias InboundIn = SSHChannelData

    let handler: () -> Void

    // To avoid multiple starts
    private var isStarted = false

    init(handler: @escaping () -> Void) {
        self.handler = handler
    }

    deinit {}

    func handlerAdded(context: ChannelHandlerContext) {
        let startupFuture = context
            .channel
            .setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .flatMap {
                // Try PTY first for interactive shells. If the server rejects
                // PTY allocation, continue to request shell without PTY.
                let ptyPromise = context.channel.eventLoop.makePromise(of: Void.self)
                let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
                    wantReply: true,
                    term: "xterm-256color",
                    terminalCharacterWidth: 120,
                    terminalRowHeight: 40,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0,
                    terminalModes: SSHTerminalModes([:])
                )
                context.triggerUserOutboundEvent(
                    ptyRequest,
                    promise: ptyPromise
                )
                return ptyPromise.futureResult.flatMapError { _ in
                    context.channel.eventLoop.makeSucceededFuture(())
                }
            }
            .flatMap {
                let shellPromise = context.channel.eventLoop.makePromise(of: Void.self)
                let shellRequest = SSHChannelRequestEvent.ShellRequest(wantReply: true)
                context.triggerUserOutboundEvent(
                    shellRequest,
                    promise: shellPromise
                )
                return shellPromise.futureResult
            }

        startupFuture.whenSuccess { [weak self] in
            self?.triggerStart()
        }
        startupFuture.whenFailure { _ in
            context.close(promise: nil)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        context.fireUserInboundEventTriggered(event)
    }

    private func triggerStart() {
        guard !isStarted else { return }
        isStarted = true
        handler()
    }
}

class ReadShellHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    let onData: (Data) -> Void

    init(onData: @escaping (Data) -> Void) {
        self.onData = onData
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let sshData = unwrapInboundIn(data)
        guard case .byteBuffer(var buffer) = sshData.data, let bytes = buffer.readData(length: buffer.readableBytes) else {
            return
        }
        switch sshData.type {
        case .channel:
            onData(bytes)
        case .stdErr:
            onData(bytes)
        default:
            break
        }
        context.fireChannelRead(data)
    }
}

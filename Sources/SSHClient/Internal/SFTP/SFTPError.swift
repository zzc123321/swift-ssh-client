//
//  Copyright © 2026 Zhang Zhichao. All rights reserved.
//  This software is provided "as is", without warranty of any kind.
//
//  =============================================================
//

import Foundation

enum SFTPError: Error {
    case unknownMessage
    case invalidPayload(type: SFTPMessageType)
    case invalidResponse
    case noResponseTarget
    case connectionClosed
    case missingResponse
    case fileHandleInvalid
    case errorStatus(SFTPMessage.Status)
    case unsupportedVersion(SFTPProtocolVersion)
}

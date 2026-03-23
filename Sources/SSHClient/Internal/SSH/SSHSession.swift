//
//  Copyright © 2026 Zhang Zhichao. All rights reserved.
//  This software is provided "as is", without warranty of any kind.
//
//  =============================================================
//

import Foundation
import NIOCore
import NIOSSH

struct SSHSessionContext {
    let channel: Channel
    let promise: Promise<Void>
}

protocol SSHSession {
    func start(in context: SSHSessionContext)
}

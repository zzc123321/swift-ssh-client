//
//  Copyright © 2026 Zhang Zhichao. All rights reserved.
//  This software is provided "as is", without warranty of any kind.
//
//  =============================================================
//

import Foundation

struct SSHCommandInvocation {
    let command: SSHCommand
    let onChunk: ((SSHCommandChunk) -> Void)?
    let onStatus: ((SSHCommandStatus) -> Void)?
}

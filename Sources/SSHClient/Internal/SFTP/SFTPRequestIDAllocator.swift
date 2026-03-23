//
//  Copyright © 2026 Zhang Zhichao. All rights reserved.
//  This software is provided "as is", without warranty of any kind.
//
//  =============================================================
//

import Foundation

protocol SFTPRequestIDAllocator {
    mutating func allocateRequestID() -> SFTPRequestID
}

struct MonotonicRequestIDAllocator: SFTPRequestIDAllocator {
    private var i: SFTPRequestID

    init(start: SFTPRequestID) {
        i = start
    }

    mutating func allocateRequestID() -> SFTPRequestID {
        defer { i = i == .max ? 0 : i + 1 }
        return i
    }
}

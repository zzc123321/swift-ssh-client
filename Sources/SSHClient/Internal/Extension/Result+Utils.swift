//
//  Copyright © 2026 Zhang Zhichao. All rights reserved.
//  This software is provided "as is", without warranty of any kind.
//
//  =============================================================
//

import Foundation

extension Result {
    func mapThrowing<New>(_ block: (Success) throws -> New) -> Result<New, Error> {
        Result<New, Error> { try block(get()) }
    }
}

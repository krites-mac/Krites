
//
//  Created by Mike Griebling on 2022-12-31.
//  Translated from an Objective-C implementation by Kostub Deshmukh.
//
//  This software may be modified and distributed under the terms of the
//  MIT license. See the LICENSE file for details.
//

import Foundation

// Krites: `@unchecked Sendable` for Swift 6 mode: its only mutable state, `nameToFontMap`, is behind an RWLock.
public class MTFontManager: @unchecked Sendable {
    
    /// The shared font manager. A constant, so that apps built with Swift 6 can use it (it was a
    /// variable with a private setter, which strict concurrency rejects as shared mutable state).
    public static let manager = MTFontManager()
    
    let kDefaultFontSize = CGFloat(20)
    
    static var fontManager : MTFontManager {
        return manager
    }

    public init() { }

    @RWLocked
    var nameToFontMap = [String: MTFont]()

    public func font(withName name:String, size:CGFloat) -> MTFont? {
        var f = self.nameToFontMap[name]
        if f == nil {
            f = MTFont(fontWithName: name, size: size)
            self.nameToFontMap[name] = f
        }

        guard let font = f else { return nil }
        if font.fontSize == size { return font }
        return font.copy(withSize: size)
    }
    
    public func latinModernFont(withSize size:CGFloat) -> MTFont? {
        MTFontManager.fontManager.font(withName: "latinmodern-math", size: size)
    }
    
    public var defaultFont: MTFont? {
        MTFontManager.fontManager.latinModernFont(withSize: kDefaultFontSize)
    }


}

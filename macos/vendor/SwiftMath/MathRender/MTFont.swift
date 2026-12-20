
import Foundation
import CoreText

//
//  Created by Mike Griebling on 2022-12-31.
//  Translated from an Objective-C implementation by Kostub Deshmukh.
//
//  This software may be modified and distributed under the terms of the
//  MIT license. See the LICENSE file for details.
//

public class MTFont {

    var defaultCGFont: CGFont!
    var ctFont: CTFont!
    var mathTable: MTFontMathTable?
    var rawMathTable: NSDictionary?

    /// Fallback font for characters not supported by the main math font.
    /// Defaults to the system font at the same size. This is particularly useful
    /// for rendering text in \text{} commands with characters outside the math font's coverage
    /// (e.g., Chinese, Japanese, Korean, emoji, etc.)
    public var fallbackFont: CTFont?

    init() {}
    
    /// `MTFont(fontWithName:)` does not load the complete math font, it only has about half the glyphs of the full math font.
    /// In particular it does not have the math italic characters which breaks our variable rendering.
    /// So we first load a CGFont from the file and then convert it to a CTFont.
    /// Krites: returns nil (instead of crashing) when a font file is missing or unreadable.
    convenience init?(fontWithName name: String, size:CGFloat) {
        self.init()
        guard let directory = MTFont.fontDirectory,
              let provider = CGDataProvider(url: directory.appendingPathComponent(name + ".otf") as CFURL),
              let cgFont = CGFont(provider),
              let plist = NSDictionary(contentsOf: directory.appendingPathComponent(name + ".plist")),
              plist["version"] as? String == "1.3" else { return nil }
        self.defaultCGFont = cgFont
        self.ctFont = CTFontCreateWithGraphicsFont(cgFont, size, nil, nil)
        self.rawMathTable = plist
        self.mathTable = MTFontMathTable(withFont: self, mathTable: plist)
    }

    /// Krites: folder holding the math font (in the app: Contents/Resources/MathFonts).
    /// A constant (was `static var`): nothing sets it, and a mutable static is not allowed in Swift 6 mode.
    public static let fontDirectory: URL? = Bundle.main.resourceURL?.appendingPathComponent("MathFonts", isDirectory: true)

    /** Returns a copy of this font but with a different size. */
    public func copy(withSize size: CGFloat) -> MTFont {
        let newFont = MTFont()
        newFont.defaultCGFont = self.defaultCGFont
        newFont.ctFont = CTFontCreateWithGraphicsFont(self.defaultCGFont, size, nil, nil)
        newFont.rawMathTable = self.rawMathTable
        newFont.mathTable = MTFontMathTable(withFont: newFont, mathTable: newFont.rawMathTable!)
        return newFont
    }
    
    func get(nameForGlyph glyph:CGGlyph) -> String {
        let name = defaultCGFont.name(for: glyph) as? String
        return name ?? ""
    }
    
    func get(glyphWithName name:String) -> CGGlyph {
        defaultCGFont.getGlyphWithGlyphName(name: name as CFString)
    }
    
    /** The size of this font in points. */
    public var fontSize:CGFloat { CTFontGetSize(self.ctFont) }
    
    deinit {
        self.ctFont = nil
        self.defaultCGFont = nil
    }
    
}

/// UTF-16 units the CSS scanner compares against. Like PlainTextRenderer it
/// reads units, not Characters: a minified stylesheet is megabytes of one line.
enum Ch {
    static let tab: UInt16 = 0x09, newline: UInt16 = 0x0A, cr: UInt16 = 0x0D, space: UInt16 = 0x20
    static let bang: UInt16 = 0x21, quote: UInt16 = 0x22, hash: UInt16 = 0x23, dollar: UInt16 = 0x24
    static let percent: UInt16 = 0x25, ampersand: UInt16 = 0x26, apostrophe: UInt16 = 0x27
    static let lparen: UInt16 = 0x28, rparen: UInt16 = 0x29, star: UInt16 = 0x2A, plus: UInt16 = 0x2B
    static let comma: UInt16 = 0x2C, minus: UInt16 = 0x2D, dot: UInt16 = 0x2E, slash: UInt16 = 0x2F
    static let colon: UInt16 = 0x3A, semicolon: UInt16 = 0x3B, equals: UInt16 = 0x3D, gt: UInt16 = 0x3E
    static let at: UInt16 = 0x40, lbracket: UInt16 = 0x5B, backslash: UInt16 = 0x5C, underscore: UInt16 = 0x5F
    static let lbrace: UInt16 = 0x7B, rbrace: UInt16 = 0x7D, tilde: UInt16 = 0x7E
}

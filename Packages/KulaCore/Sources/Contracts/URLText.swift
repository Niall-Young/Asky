import Foundation

@_spi(Asky) public enum URLText {
    public static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?]}»\"'")

    /// Keep balanced parentheses in URLs while removing punctuation and unmatched closing parentheses.
    public static func trimTrailingPunctuation(_ candidate: String, punctuation: CharacterSet = trailingPunctuation) -> String {
        var raw = candidate
        while let last = raw.last {
            if last == ")" {
                let opens = raw.filter { $0 == "(" }.count
                let closes = raw.filter { $0 == ")" }.count
                guard closes > opens else { break }
            } else {
                guard let scalar = last.unicodeScalars.first, punctuation.contains(scalar) else { break }
            }
            raw.removeLast()
        }
        return raw
    }
}

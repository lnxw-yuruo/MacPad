import Foundation

struct SearchOptions: Codable, Equatable {
    var query = ""
    var replacement = ""
    var caseSensitive = false
    var wholeWord = false
    var regularExpression = false
    var wrapAround = true
}

import Foundation

enum SearchService {
    struct RegexBudget {
        private let deadline: TimeInterval
        private let now: () -> TimeInterval
        init(duration: TimeInterval = 2, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
            self.now = now
            deadline = now() + duration
        }
        var expired: Bool { now() >= deadline }
    }
    enum Failure: LocalizedError {
        case timeLimit
        var errorDescription: String? {
            "正则表达式执行超时，请简化表达式。"
        }
    }
    /// ICU progress callbacks allow cancellation and an elapsed-time budget even
    /// when catastrophic backtracking has not produced its first match.
    static func enumerate(_ regex: NSRegularExpression, in text: String, options: SearchOptions,
                                  range: NSRange, using body: (NSTextCheckingResult?, NSRegularExpression.MatchingFlags, UnsafeMutablePointer<ObjCBool>) -> Void) throws {
        let budget = RegexBudget()
        var timedOut = false
        regex.enumerateMatches(in: text, options: [.reportProgress], range: range) { match, flags, stop in
            if Task.isCancelled { stop.pointee = true; return }
            if options.regularExpression && budget.expired { timedOut = true; stop.pointee = true; return }
            body(match, flags, stop)
        }
        try Task.checkCancellation()
        if timedOut { throw Failure.timeLimit }
    }
    static func expression(_ options: SearchOptions) throws -> NSRegularExpression {
        var pattern = options.regularExpression ? options.query : NSRegularExpression.escapedPattern(for: options.query)
        if options.wholeWord { pattern = "(?<![\\p{L}\\p{M}\\p{N}\\p{Pc}])(?:\(pattern))(?![\\p{L}\\p{M}\\p{N}\\p{Pc}])" }
        var regexOptions: NSRegularExpression.Options = options.regularExpression ? [.anchorsMatchLines] : []
        if !options.caseSensitive { regexOptions.insert(.caseInsensitive) }
        return try NSRegularExpression(pattern: pattern, options: regexOptions)
    }
    static func matches(in text: String, options: SearchOptions, limit: Int? = nil) throws -> [NSRange] {
        guard !options.query.isEmpty else { return [] }
        let regex = try expression(options)
        if let limit, limit <= 0 { return [] }
        var results: [NSRange] = []
        try enumerate(regex, in: text, options: options, range: NSRange(location: 0, length: (text as NSString).length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            results.append(match.range)
            if let limit, results.count >= limit { stop.pointee = true }
        }
        try Task.checkCancellation()
        return results
    }
    static func count(in text: String, options: SearchOptions) throws -> Int {
        guard !options.query.isEmpty else { return 0 }
        let regex = try expression(options)
        var count = 0
        try enumerate(regex, in: text, options: options, range: NSRange(location: 0, length: (text as NSString).length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            if match != nil { count += 1 }
        }
        try Task.checkCancellation()
        return count
    }
    static func findAndCount(in text: String, options: SearchOptions, from offset: Int, backwards: Bool = false, collectMatches: Bool = false) throws -> (range: NSRange?, count: Int, matches: [NSRange]) {
        guard !options.query.isEmpty else { return (nil, 0, []) }
        let regex = try expression(options)
        var first: NSRange?
        var last: NSRange?
        var best: NSRange?
        var count = 0
        var matches: [NSRange] = []
        try enumerate(regex, in: text, options: options, range: NSRange(location: 0, length: (text as NSString).length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let range = match?.range else { return }
            count += 1
            if collectMatches && range.length > 0 { matches.append(range) }
            if first == nil { first = range }
            last = range
            if backwards {
                if range.location < offset { best = range }
            } else if best == nil && range.location >= offset { best = range }
        }
        try Task.checkCancellation()
        if best == nil, options.wrapAround { best = backwards ? last : first }
        return (best, count, matches)
    }
    static func find(in text: String, options: SearchOptions, from offset: Int, backwards: Bool = false) throws -> NSRange? {
        try findAndCount(in: text, options: options, from: offset, backwards: backwards).range
    }
    static func replacement(in text: String, range: NSRange, options: SearchOptions) throws -> String {
        guard options.regularExpression else { return options.replacement }
        let regex = try expression(options)
        let length = (text as NSString).length
        guard range.location >= 0, range.location <= length, range.length >= 0, range.length <= length - range.location else { return options.replacement }
        var result: NSTextCheckingResult?
        try enumerate(regex, in: text, options: options, range: NSRange(location: 0, length: length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            if match.range == range { result = match; stop.pointee = true }
            else if match.range.location > range.location { stop.pointee = true }
        }
        try Task.checkCancellation()
        guard let result else { return options.replacement }
        return regex.replacementString(for: result, in: text, offset: 0, template: options.replacement)
    }
    static func replaceAll(in text: String, options: SearchOptions) throws -> (text: String, count: Int) {
        try Task.checkCancellation()
        guard !options.query.isEmpty else { return (text, 0) }
        let regex = try expression(options)
        let source = text as NSString
        let output = NSMutableString(string: "")
        var position = 0
        var count = 0
        let template = options.regularExpression ? options.replacement : NSRegularExpression.escapedTemplate(for: options.replacement)
        try enumerate(regex, in: text, options: options, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            output.append(source.substring(with: NSRange(location: position, length: match.range.location - position)))
            output.append(regex.replacementString(for: match, in: text, offset: 0, template: template))
            position = NSMaxRange(match.range)
            count += 1
        }
        try Task.checkCancellation()
        guard count > 0 else { return (text, 0) }
        output.append(source.substring(from: position))
        return (output as String, count)
    }
}

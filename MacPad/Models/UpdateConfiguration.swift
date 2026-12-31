import Foundation

/// Only the production website edition may start an updater. No runtime URL overrides.
struct UpdateConfiguration {
    let feedURL: URL
    let publicKey: String
    static var productionDirect: Bool {
#if MACPAD_DIRECT && !MACPAD_UPDATE_QA && !DEBUG
        return MacPadEnvironment.testRoot == nil
#else
        return false
#endif
    }
    init?(info: [String: Any], productionDirect: Bool) {
        guard productionDirect,
              info["MacPadDistributionChannel"] as? String == "direct",
              let feed = info["SUFeedURL"] as? String,
              feed == "https://usemacpad.com/updates/appcast.xml",
              let url = URL(string: feed),
              let key = info["SUPublicEDKey"] as? String,
              let bytes = Data(base64Encoded: key), bytes.count == 32,
              bytes.base64EncodedString() == key else { return nil }
        feedURL = url
        publicKey = key
    }
#if MACPAD_UPDATE_QA
    /// Private harness only. Production has no runtime feed or data-root override.
    static func updateQA(info: [String: Any]) -> UpdateConfiguration? {
        guard info["CFBundleIdentifier"] as? String == "local.macpad.updates.qa",
              info["MacPadDistributionChannel"] as? String == "update-qa",
              info["MacPadUpdateQA"] as? Bool == true,
              updateQARoot(info: info) != nil,
              let feed = info["SUFeedURL"] as? String,
              let parts = URLComponents(string: feed), parts.scheme == "http",
              parts.host == "127.0.0.1", let port = parts.port, (1...65535).contains(port),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path == "/updates/appcast.xml", let url = parts.url,
              let key = info["SUPublicEDKey"] as? String,
              let bytes = Data(base64Encoded: key), bytes.count == 32,
              bytes.base64EncodedString() == key else { return nil }
        return UpdateConfiguration(feedURL: url, publicKey: key)
    }
    static func updateQARoot(info: [String: Any]) -> URL? {
        guard let path = info["MacPadTestRoot"] as? String, path.hasPrefix("/") else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard root.path == path, root.lastPathComponent.hasPrefix("MacPad-update-qa-"),
              root.resolvingSymlinksInPath().path == root.path else { return nil }
        return root
    }
    private init(feedURL: URL, publicKey: String) { self.feedURL = feedURL; self.publicKey = publicKey }
#endif

}

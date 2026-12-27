import Foundation

/// Looks for a newer AgentShift. The app installs it; this is what agents and the command use to ask for that.
public enum Release {
    public static let page = "https://github.com/aldo555/agentshift/releases/latest"
    /// The app checks for this file every few seconds, and right away when it appears.
    public static let requestFile = "update-now.json"

    /// Where this copy gets its updates. Nil when someone built it from the source.
    static func feed(app: String?) -> URL? {
        guard let app, let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist") else { return nil }
        return (info["SUFeedURL"] as? String).flatMap(URL.init(string:))
    }

    /// The highest version in a list of updates.
    static func newest(in feed: Data) -> String? {
        final class Reader: NSObject, XMLParserDelegate {
            var versions: [String] = [], text: String?
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
                if name == "sparkle:shortVersionString" { text = "" }
                if name == "enclosure", let version = attributes["sparkle:shortVersionString"] { versions.append(version) }
            }
            func parser(_ parser: XMLParser, foundCharacters string: String) { text? += string }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
                if let found = text?.trimmingCharacters(in: .whitespacesAndNewlines), !found.isEmpty { versions.append(found) }
                text = nil
            }
        }
        let reader = Reader(), parser = XMLParser(data: feed)
        parser.delegate = reader
        parser.parse()
        return reader.versions.max { isNewer($1, than: $0) }
    }

    /// 1.10 is newer than 1.9.
    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }
}

extension Remote {
    /// Looks for a new version, and has the app install it if there is one.
    public func update() async throws -> String {
        guard let feed = Release.feed(app: AppLocation.app) else {
            return "This is AgentShift \(AgentShift.version), built from the source on this Mac, so it doesn’t update itself. The newest release is at \(Release.page)."
        }
        let found = try? await URLSession(configuration: .ephemeral).data(from: feed)
        guard let found, (found.1 as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? true, let newest = Release.newest(in: found.0) else {
            throw AgentShiftError("AgentShift couldn’t reach GitHub to look for updates. Try again later.")
        }
        guard Release.isNewer(newest, than: AgentShift.version) else { return "AgentShift \(AgentShift.version) is the newest version." }
        try Store(paths: paths).save(Date(), to: Release.requestFile)
        guard await AppLocation.openInBackground() else { throw AgentShiftError("AgentShift \(newest) is out, but the app didn’t open to install it. It’s also at \(Release.page).") }
        return "AgentShift \(newest) is out, and this Mac has \(AgentShift.version). The app is downloading it now and reopens by itself when it’s done. A shift that’s on stays on."
    }
}

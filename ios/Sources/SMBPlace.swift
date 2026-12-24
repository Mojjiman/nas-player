import Foundation

/// The parts of an SMB address, decoded.
struct SMBPlace: Equatable {
    /// With the port, if there is one.
    let server: String
    let share: String
    /// Without a slash in front.
    let path: String

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "smb", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host, !host.isEmpty else { return nil }
        let names = parts.percentEncodedPath.split(separator: "/").compactMap { String($0).removingPercentEncoding }
        guard names.count >= 2 else { return nil }
        // libsmb2 wants the brackets of IPv6, whether or not Foundation keeps them.
        let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        server = name + (parts.port.map { ":\($0)" } ?? "")
        share = names[0]
        path = names.dropFirst().joined(separator: "/")
    }
}

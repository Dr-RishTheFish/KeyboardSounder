import Foundation

/// Parses and dispatches `keyboardsounder://` deep-link automation commands.
public enum URLCommandHandler {
    /// Parses a `keyboardsounder://` URL into a typed `AppURLAction`.
    ///
    /// Supported commands:
    /// - `keyboardsounder://toggle`
    /// - `keyboardsounder://enable`
    /// - `keyboardsounder://disable`
    /// - `keyboardsounder://pack/<id>`
    /// - `keyboardsounder://volume/<0-100>`
    /// - `keyboardsounder://spatial/<on|off|toggle>`
    /// - `keyboardsounder://mouse/<on|off|toggle>`
    public static func parse(_ url: URL) -> AppURLAction? {
        guard url.scheme?.lowercased() == "keyboardsounder" else {
            return nil
        }

        var segments: [String] = []
        if let host = url.host, !host.isEmpty {
            segments.append(host)
        }
        for component in url.pathComponents where component != "/" && !component.isEmpty {
            segments.append(component)
        }

        guard let command = segments.first?.lowercased() else {
            return nil
        }

        switch command {
        case "toggle":
            return segments.count == 1 ? .toggle : nil
        case "enable":
            return segments.count == 1 ? .enable : nil
        case "disable":
            return segments.count == 1 ? .disable : nil
        case "pack":
            guard segments.count == 2 else { return nil }
            let packID = segments[1].trimmingCharacters(in: .whitespacesAndNewlines)
            return packID.isEmpty ? nil : .setPack(packID)
        case "volume":
            guard segments.count == 2,
                  let percent = Double(segments[1]),
                  percent.isFinite,
                  percent >= 0.0,
                  percent <= 100.0 else {
                return nil
            }
            return .setVolume(percent / 100.0)
        case "spatial":
            guard segments.count == 2, let mode = parseToggleState(segments[1]) else {
                return nil
            }
            return .setSpatial(mode)
        case "mouse":
            guard segments.count == 2, let mode = parseToggleState(segments[1]) else {
                return nil
            }
            return .setMouse(mode)
        default:
            return nil
        }
    }

    /// Parses and routes a `keyboardsounder://` URL through `AppCommandRouter.shared`.
    @MainActor
    @discardableResult
    public static func handle(_ url: URL) async -> Bool {
        guard let action = parse(url) else { return false }
        guard AppCommandRouter.shared.handler != nil else { return false }
        await AppCommandRouter.shared.dispatch(action)
        return true
    }

    /// Returns `Optional<Bool>.some(Bool)` for explicit on/off values, `Optional<Bool>.none` for `"toggle"`,
    /// or `nil` (outer optional) if the argument is invalid.
    private static func parseToggleState(_ raw: String) -> Bool?? {
        switch raw.lowercased() {
        case "on", "true", "1":
            return .some(true)
        case "off", "false", "0":
            return .some(false)
        case "toggle":
            return .some(nil)
        default:
            return nil
        }
    }
}

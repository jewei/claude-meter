import Foundation

/// What the app can ask of the root daemon.
///
/// A request carries at most a number of seconds, never a path, a command, or text. So the
/// worst that a caller can do is to delay sleep, and only while it keeps asking.
@objc public protocol AwakeRequests {
    /// Keeps the Mac awake for `seconds` from now, also with the lid shut, but only while it is
    /// plugged in. Each request replaces the time of the one before. Replies whether macOS
    /// accepted it.
    func stayAwake(seconds: Double, reply: @escaping @Sendable (Bool) -> Void)

    /// Lets the Mac sleep again. A Mac with its lid shut sleeps at once, unless it runs on power
    /// and an external display. Replies whether macOS accepted it.
    func letSleep(reply: @escaping @Sendable (Bool) -> Void)
}

/// How the app and the daemon find and trust each other.
public enum AwakeService {
    private static let team = "4L4SS26L9J"

    /// The daemon of the app `bundleID`: its launchd label, Mach service, and code identifier.
    /// A development build has its own daemon.
    public static func name(ofApp bundleID: String) -> String {
        bundleID + ".awake"
    }

    /// A code requirement that only `identifier`, signed by the release team, meets. The
    /// daemon accepts only its app, and the app talks only to its daemon.
    public static func requirement(for identifier: String) -> String {
        #"anchor apple generic and identifier "\#(identifier)""#
            + #" and certificate leaf[subject.OU] = "\#(team)""#
    }
}

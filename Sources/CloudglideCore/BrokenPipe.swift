import Foundation

/// The app talks to helper programs, such as `claude` and `codex`. When one quits just before it is written to,
/// the system ends the writing program too, without a word. Now the write only fails, and the caller handles that.
public enum BrokenPipe {
    public static func survive() { _ = signal(SIGPIPE, SIG_IGN) }
}

import Foundation
import IOKit
import IOKit.pwr_mgt

/// Reports when the lid opens or shuts, and when the power adapter comes or goes.
public enum LidMonitor {
    /// `kIOPMMessageClamshellStateChange`. A C macro builds it, so Swift does not import it.
    private static let lidMessage: UInt32 = 0xE003_4100

    /// One element for each change from now on, until the task that reads it is cancelled.
    /// Changes that come while the reader is busy count as one.
    public static func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let queue = DispatchQueue(label: "com.jewei.claudemeter.lid")
            // Unsafe only by name: after this closure, only `queue` uses the port.
            nonisolated(unsafe) let port = IONotificationPortCreate(kIOMainPortDefault)
            IONotificationPortSetDispatchQueue(port, queue)
            let reader = Unmanaged.passRetained(Reader(continuation))
            let root = IOServiceGetMatchingService(
                kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
            var notification: io_object_t = IO_OBJECT_NULL
            let result = IOServiceAddInterestNotification(
                port, root, kIOGeneralInterest,
                { reader, _, message, _ in
                    guard message == LidMonitor.lidMessage, let reader else { return }
                    Unmanaged<Reader>.fromOpaque(reader).takeUnretainedValue().report()
                }, reader.toOpaque(), &notification)
            IOObjectRelease(root)
            continuation.onTermination = { [notification] _ in
                queue.async {
                    IOObjectRelease(notification)
                    IONotificationPortDestroy(port)
                    reader.release()
                }
            }
            if result != KERN_SUCCESS {
                Log(.app).error("The lid is not watched: IOKit error \(result)")
                continuation.finish()
            }
        }
    }

    /// Carries the stream through the C callback.
    private final class Reader: Sendable {
        private let continuation: AsyncStream<Void>.Continuation

        init(_ continuation: AsyncStream<Void>.Continuation) {
            self.continuation = continuation
        }

        func report() { continuation.yield() }
    }
}

import AwakeDaemon

// The root daemon that keeps the Mac awake with the lid shut. The app registers it with macOS
// (App/LaunchDaemons), and it accepts requests from that app only.
#if DEBUG
    AwakeListener.run(forApp: "com.jewei.claudemeter.debug")
#else
    AwakeListener.run(forApp: "com.jewei.claudemeter")
#endif

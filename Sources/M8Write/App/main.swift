import AppKit

// Writing to a command-line tool that has already quit would otherwise kill M8 Write.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
// NSApplication.delegate is a weak property, so without withExtendedLifetime
// Swift's ARC optimizer (at -O) can release `delegate` before app.run() starts,
// dropping all strong references and causing a crash in the autorelease pool drain.
withExtendedLifetime(delegate) { app.run() }

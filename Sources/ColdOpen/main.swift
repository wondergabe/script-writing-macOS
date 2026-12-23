import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
_ = ScriptDocumentController() // the first one made becomes the shared controller
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()

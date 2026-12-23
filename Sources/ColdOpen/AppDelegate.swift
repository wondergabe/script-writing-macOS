import AppKit
import ScriptCore

enum AppInfo {
    static let name = "Storyline"
}

extension Paper {
    static var preferred: Paper {
        get {
            UserDefaults.standard.string(forKey: "paper").flatMap(Paper.init)
                ?? (Locale.current.measurementSystem == .us ? .letter : .a4)
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "paper")
            NotificationCenter.default.post(name: .paperChanged, object: nil)
        }
    }
}

extension Notification.Name {
    static let paperChanged = Notification.Name("ColdOpen.paperChanged")
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        // Not application(_:open:), which would also take over opening files.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openLink(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func openLink(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        joinWindow.show(filled: event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue ?? "")
    }

    private let joinWindow = JoinWindow()

    @objc func joinScript(_ sender: Any?) {
        // An invite that was just copied is almost certainly the one to use.
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        joinWindow.show(filled: copied.contains("coldopen://join/") && Invite(copied) != nil || PrivateLink(copied) != nil ? copied : "")
    }

    func applicationDidFinishLaunching(_ notification: Notification) { NSApp.activate(ignoringOtherApps: true) }

    /// With nothing open, choosing what to write comes before a page to write on.
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        StartWindow.shared.show()
        return true
    }

    @objc func showStart(_ sender: Any?) { StartWindow.shared.show() }

    func applicationWillTerminate(_ notification: Notification) {
        for case let document as ScriptDocument in NSDocumentController.shared.documents { document.keepProject(now: true) }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func setPaper(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let paper = Paper(rawValue: raw) { Paper.preferred = paper }
    }

    @objc func toggleSuggestions(_ sender: Any?) {
        UserDefaults.standard.set(!suggestions, forKey: "suggestions")
    }

    private var suggestions: Bool { UserDefaults.standard.object(forKey: "suggestions") as? Bool ?? true }

    @objc func importScript(_ sender: Any?) { ScriptImport.chooseFiles() }

    @objc func openSample(_ sender: Any?) {
        guard let url = Bundle.main.url(forResource: "Sample", withExtension: "fountain"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { NSSound.beep(); return }
        let document = ScriptDocument()
        document.adopt(Fountain.parse(text), named: "Sample Script", keep: false)
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(setPaper(_:)) {
            item.state = item.representedObject as? String == Paper.preferred.rawValue ? .on : .off
        } else if item.action == #selector(toggleSuggestions(_:)) {
            item.state = suggestions ? .on : .off
        }
        return true
    }
}

/// Lists the shared projects this Mac knows, whether or not they were saved as files.
private final class SharedMenu: NSObject, NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        let all = SharedStore.all()
        menu.items = all.map { project in
            let i = NSMenuItem(title: project.title, action: #selector(open(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = project.id
            return i
        }
        if all.isEmpty {
            menu.items = [NSMenuItem(title: "None Yet", action: nil, keyEquivalent: "")]
        }
    }
    @objc private func open(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String, let project = SharedStore.get(id) { ScriptDocument.open(project) }
    }
}

enum MainMenu {
    private static func item(_ title: String, _ action: Selector?, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command,
                             tag: Int = 0, object: Any? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { i.keyEquivalentModifierMask = flags }
        i.tag = tag
        i.representedObject = object
        return i
    }

    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let m = NSMenu(title: title)
        m.items = items
        holder.submenu = m
        return holder
    }

    static let writingKinds: [ElementKind] = [.sceneHeading, .action, .character, .parenthetical, .dialogue, .transition, .shot]
    static let otherKinds: [ElementKind] = [.centered, .lyrics, .section, .synopsis, .note, .omitted, .pageBreak]

    private static let sharedMenu = SharedMenu()
    private static func sharedProjects() -> NSMenuItem {
        let m = menu("Shared Projects", [])
        m.submenu?.delegate = sharedMenu
        return m
    }

    static func build() -> NSMenu {
        let line = { NSMenuItem.separator() }
        let name = AppInfo.name
        typealias T = PageTextView
        typealias W = ScriptWindowController

        let services = menu("Services", [])
        NSApp.servicesMenu = services.submenu
        let app = menu(name, [
            item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), line(), services, line(),
            item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), line(),
            item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
        ])

        let recent = menu("Open Recent", [item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)))])
        // AppKit fills this menu once it knows its name.
        recent.submenu?.perform(NSSelectorFromString("_setMenuName:"), with: "NSRecentDocumentsMenu")
        let file = menu("File", [
            item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"), recent,
            item("Import PDF or Final Draft…", #selector(AppDelegate.importScript(_:)), "o", [.command, .shift]), line(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save…", #selector(NSDocument.save(_:)), "s"),
            item("Duplicate", #selector(NSDocument.duplicate(_:)), "s", [.command, .shift]),
            item("Rename…", #selector(NSDocument.rename(_:))),
            item("Move To…", #selector(NSDocument.move(_:))),
            menu("Revert To", [item("Last Saved Version", #selector(NSDocument.revertToSaved(_:))),
                               item("Browse All Versions…", #selector(NSDocument.browseVersions(_:)))]), line(),
            item("Share…", #selector(W.writeTogether(_:)), "i", [.command, .shift]),
            item("Join a Script…", #selector(AppDelegate.joinScript(_:)), "j", [.command, .shift]), sharedProjects(), line(),
            item("Export as PDF…", #selector(ScriptDocument.exportPDF(_:)), "e", [.command, .shift]),
            item("Export as Final Draft (FDX)…", #selector(ScriptDocument.exportFDX(_:))), line(),
            item("Title Page…", #selector(W.editTitlePage(_:)), "t", [.command, .shift]),
            item("Print…", #selector(NSDocument.printDocument(_:)), "p"),
        ])

        let edit = menu("Edit", [
            item("Undo", #selector(T.undo(_:)), "z"), item("Redo", #selector(T.redo(_:)), "z", [.command, .shift]), line(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Delete", #selector(NSText.delete(_:))), item("Select All", #selector(NSText.selectAll(_:)), "a"), line(),
            menu("Find", [
                item("Find…", #selector(NSTextView.performFindPanelAction(_:)), "f", tag: NSTextFinder.Action.showFindInterface.rawValue),
                item("Find and Replace…", #selector(NSTextView.performFindPanelAction(_:)), "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue),
                item("Find Next", #selector(NSTextView.performFindPanelAction(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue),
                item("Find Previous", #selector(NSTextView.performFindPanelAction(_:)), "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue),
            ]),
            menu("Spelling", [
                item("Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:)), ":"),
                item("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:))),
            ]),
            item("Jot Down an Idea…", #selector(W.jotDown(_:)), "j"), line(),
            item("Suggest Names and Places", #selector(AppDelegate.toggleSuggestions(_:))),
        ])

        let elements = menu("Element", writingKinds.enumerated().map {
            item($1.title, #selector(T.setElement(_:)), "\($0 + 1)", object: $1.rawValue)
        } + [line()] + otherKinds.map { item($0.title, #selector(T.setElement(_:)), object: $0.rawValue) } + [
            line(), item("Dual Dialogue", #selector(T.toggleDualDialogue(_:)), "d"),
        ])

        let format = menu("Format", [
            item("Bold", #selector(T.toggleBold(_:)), "b"), item("Italic", #selector(T.toggleItalic(_:)), "i"),
            item("Underline", #selector(T.toggleUnderline(_:)), "u"), line(),
            item("Check Format", #selector(W.checkFormat(_:)), "k", [.command, .shift]), line(),
            item("Number Scenes", #selector(T.numberScenes(_:))),
            item("Remove Scene Numbers", #selector(T.removeSceneNumbers(_:))), line(),
            menu("Paper", Paper.allCases.map { item($0.title, #selector(AppDelegate.setPaper(_:)), object: $0.rawValue) }),
        ])

        let view = menu("View", [
            item("Script", #selector(W.showScript(_:)), "1", [.command, .option]),
            item("Index Cards", #selector(W.showCards(_:)), "2", [.command, .option]), line(),
            item("Focus on Writing", #selector(W.toggleFocus(_:)), "f", [.command, .shift]),
            item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("Script Report…", #selector(W.showReport(_:)), "r", [.command, .shift]), line(),
            item("Zoom In", #selector(W.zoomIn(_:)), "+"), item("Zoom Out", #selector(W.zoomOut(_:)), "-"),
            item("Actual Size", #selector(W.zoomActual(_:)), "0"), line(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])

        let window = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))),
            line(), item("Welcome to \(name)", #selector(AppDelegate.showStart(_:))), item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = window.submenu
        let help = menu("Help", [item("Open Sample Script", #selector(AppDelegate.openSample(_:)))])
        NSApp.helpMenu = help.submenu

        let main = NSMenu()
        main.items = [app, file, edit, elements, format, view, window, help]
        return main
    }
}

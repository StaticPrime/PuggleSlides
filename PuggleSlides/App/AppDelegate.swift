import AppKit
import CloudKit
import PuggleSlidesKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MenuBuilder.makeMainMenu()
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
        CollaborationController.shared = CollaborationController(service: makeCollaborationService())
        // The splash screen and the update check, before any presentation opens.
        let updates = UpdateController.shared
        updates.onHandoff = { LaunchHandoff($0)?.perform() }
        updates.handoffsForOpenDocuments = { LaunchHandoff.forOpenSharedCopies() }
        updates.start()
    }

    // MARK: Opening presentations, once the app has opened (see UpdateController)

    func application(_ application: NSApplication, open urls: [URL]) {
        UpdateController.shared.whenLaunched(opening: urls)
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        UpdateController.shared.whenLaunchedOpenUntitled()
        return true
    }

    /// Never while macOS's installer is changing the app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        UpdateController.shared.isInstalling ? .terminateCancel : .terminateNow
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // AppKit opens no untitled presentation while the splash screen is up, so the update controller does, when this
        // launch is one that would have.
        UpdateController.shared.launchIsDefault = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false
        CollaborationController.shared.start()
        #if DEBUG
        DebugLaunchOptions.runIfRequested()
        SelfTest.runIfRequested()
        #endif
    }

    /// iCloud, where presentations are shared; in debug runs that ask for it, a stand-in for it.
    private func makeCollaborationService() -> CollaborationService {
        #if DEBUG
        if StandInCloud.isRequested { return StandInCollaboration(me: StandInCloud.me, cloud: .shared) }
        #endif
        if CloudKitCollaboration.isEntitled { return CloudKitCollaboration() }
        return UnavailableCollaboration(reason: "Sharing goes through iCloud, which this copy of PuggleSlides isn’t signed to use.")
    }

    // MARK: Shared presentations

    /// Joins a presentation someone shared, from the link they sent, and opens it.
    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        UpdateController.shared.whenLaunched(handoff: metadata.share.url.map { LaunchHandoff.invitation($0).encoded }) {
            CollaborationController.shared.accept(metadata)
        }
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        CollaborationController.shared.receivedPush(userInfo)
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showAboutWindow(_ sender: Any?) { AboutWindowController.show() }

    /// PuggleSlides ▸ Check for Updates…: what it finds shows on the window in front (not on Find and replace, floating
    /// over it).
    @objc func checkForUpdates(_ sender: Any?) {
        UpdateController.shared.checkForUpdates(in: NSApp.mainWindow ?? NSApp.keyWindow)
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.show() }
}

/// Something PuggleSlides was asked to open as it started, kept for the new version when it restarts to finish updating
/// first (presentations with files are opened in the new version directly).
enum LaunchHandoff: Codable {
    /// An invitation link to a presentation someone shared.
    case invitation(URL)
    /// A presentation someone shares, open here or named by a notification.
    case shared(id: UUID, ownerID: String, title: String)

    var encoded: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    init?(_ encoded: String) {
        guard let handoff = try? JSONDecoder().decode(LaunchHandoff.self, from: Data(encoded.utf8)) else { return nil }
        self = handoff
    }

    func perform() {
        guard let controller = CollaborationController.shared else { return }
        switch self {
        case let .invitation(url):
            controller.openInvitationLink(url) { error in
                guard let error else { return }
                let alert = NSAlert()
                alert.messageText = "The shared presentation couldn’t be opened."
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        case let .shared(id, ownerID, title):
            let entry = controller.sharedWithMe.first { $0.id == id } ?? SharedDocumentEntry(id: id, title: title, ownerName: "", ownerID: ownerID)
            controller.openShared(entry)
        }
    }

    /// The open presentations someone else shares, which have no file of their own here.
    static func forOpenSharedCopies() -> [String] {
        NSDocumentController.shared.documents.compactMap { ($0 as? PresentationDocument)?.sharedCopy }.map {
            LaunchHandoff.shared(id: $0.id, ownerID: $0.ownerID, title: $0.title).encoded
        }
    }
}

#if DEBUG
/// Launch arguments used during development to check rendering without manual interaction:
/// `-PPSampleDocument YES` fills new presentations with sample slides, and
/// `-PPSnapshot <file name>` writes a PNG of the first window to the app's temporary folder and quits.
enum DebugLaunchOptions {
    static var wantsSample: Bool { UserDefaults.standard.bool(forKey: "PPSampleDocument") }
    /// The window `-PPOpenFile` opened, which the other options then act on.
    static var openedWindow: DocumentWindowController?

    /// `-PPBenchmark YES`: a 300-slide deck, timed for drawing slides and thumbnails and for editing.
    static func runBenchmark() {
        guard UserDefaults.standard.bool(forKey: "PPBenchmark") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let window = NSApp.windows.compactMap({ $0.windowController as? DocumentWindowController }).first,
                  let document = window.presentationDocument else { return }
            let sample = SampleContent.make()
            var presentation = sample
            presentation.slides = (0..<300).map { presentation.duplicate(sample.slides[$0 % sample.slides.count]) }
            document.presentation = presentation
            window.controller.reloadFromDocument()
            let start = Date()
            for slide in presentation.slides.prefix(60) {
                _ = SlideRenderer.image(of: slide, in: presentation, size: CGSize(width: 158, height: 89))
            }
            print(String(format: "BENCHMARK: 60 thumbnails: %.1f ms each", Date().timeIntervalSince(start) * 1000 / 60))
            let drawStart = Date()
            for index in 0..<30 {
                window.controller.selectSlide(presentation.slides[index].id)
                window.canvas.display()
            }
            print(String(format: "BENCHMARK: canvas: %.1f ms per slide", Date().timeIntervalSince(drawStart) * 1000 / 30))
            let editStart = Date()
            window.controller.newSlide()
            print(String(format: "BENCHMARK: new slide with undo: %.1f ms", Date().timeIntervalSince(editStart) * 1000))
            fflush(stdout)
            exit(0)
        }
    }

    static func runIfRequested() {
        runBenchmark()
        // `-PPAppearance dark` (or light) sets the appearance the app runs under; its windows stay light either way.
        if let appearance = UserDefaults.standard.string(forKey: "PPAppearance") {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        // `-PPOpenFile name.pptx`: opens a file from the app's temporary folder.
        if let file = UserDefaults.standard.string(forKey: "PPOpenFile") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(file)
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
                if let error { print("PPOpenFile: \(error.localizedDescription)") }
                if let document = document as? PresentationDocument {
                    print("PPOpenFile: \(document.presentation.slides.count) slides, warnings \(document.importWarnings.map(\.rawValue).sorted())")
                    openedWindow = document.windowControllers.first as? DocumentWindowController
                }
            }
        }
        guard let name = UserDefaults.standard.string(forKey: "PPSnapshot") else { return }
        let defaults = UserDefaults.standard
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let controller = openedWindow ?? NSApp.windows.compactMap({ $0.windowController as? DocumentWindowController }).first else { return }
            // In front, so the glass looks as it does in use. Panels and other windows asked for below open over it.
            NSApp.activate()
            controller.window?.makeKeyAndOrderFront(nil)
            let width = defaults.double(forKey: "PPWindowWidth"), height = defaults.double(forKey: "PPWindowHeight")
            if width > 0 || height > 0, let window = controller.window {
                window.setContentSize(NSSize(width: width > 0 ? width : window.contentLayoutRect.width,
                                             height: height > 0 ? height : window.contentLayoutRect.height))
            }
            let slide = defaults.integer(forKey: "PPSlide")
            if slide > 0, controller.controller.presentation.slides.indices.contains(slide - 1) {
                controller.controller.selectSlide(controller.controller.presentation.slides[slide - 1].id)
            }
            let zoom = defaults.double(forKey: "PPZoom")
            if zoom > 0 { controller.setZoom(zoom) }
            if let element = defaults.object(forKey: "PPSelect") as? String, let index = Int(element),
               let slide = controller.controller.currentSlide, slide.elements.indices.contains(index - 1) {
                controller.controller.selectElements([slide.elements[index - 1].id])
                if defaults.bool(forKey: "PPEditText") {
                    controller.canvas.beginEditing(slide.elements[index - 1].id, at: nil)
                    controller.canvas.editor?.textView.selectAll(nil)
                }
            }
            if defaults.bool(forKey: "PPHideNotes") {
                controller.state.showsSpeakerNotes = false
                controller.applyNotesVisibility()
            }
            if let name = defaults.string(forKey: "PPTheme"), let design = BuiltInThemes.designs.first(where: { $0.name == name }) {
                controller.controller.applyTheme(BuiltInThemes.make(design, slideSize: controller.controller.presentation.slideSize))
            }
            if let name = defaults.string(forKey: "PPWriteFile"), let format = PresentationFormat(typeName: (name as NSString).pathExtension) {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                do {
                    try PresentationIO.write(controller.controller.presentation, format: format).write(to: url)
                    print("PPWriteFile: wrote \(url.path)")
                } catch {
                    print("PPWriteFile: failed \(error)")
                }
            }
            // `-PPDownload pdf,svg`: writes each File ▸ Download format to download.<extension> in the temporary folder.
            for name in (defaults.string(forKey: "PPDownload") ?? "").split(separator: ",") {
                guard let format = DownloadFormat.allCases.first(where: { $0.fileExtension == name }) else { continue }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("download.\(name)")
                do {
                    try controller.downloadData(format).write(to: url)
                    print("PPDownload: wrote \(url.path)")
                } catch {
                    print("PPDownload: \(name) failed \(error)")
                }
            }
            // `-PPPrintLayout notes|handout6 -PPPrintLandscape YES`: the print preview's starting settings.
            if let layout = defaults.string(forKey: "PPPrintLayout") {
                if layout == "notes" { controller.printSettings.layout = .slidesWithNotes }
                if layout.hasPrefix("handout"), let count = Int(layout.dropFirst(7)) { controller.printSettings.layout = .handout(count) }
                controller.printSettings.landscape = defaults.bool(forKey: "PPPrintLandscape")
            }
            switch defaults.string(forKey: "PPSidebar") {
            case "themes": controller.showSidebar(.themes)
            case "formatOptions": controller.showSidebar(.formatOptions)
            case "chartEditor": controller.showSidebar(.chartEditor)
            case "comments": controller.showSidebar(.comments)
            default: break
            }
            switch defaults.string(forKey: "PPOpenSheet") {
            case "shortcuts": controller.ppShowShortcuts(nil)
            case "background": controller.showBackgroundDialog()
            case "pageSetup": controller.ppPageSetup(nil)
            case "slideNumbers": controller.ppSlideNumbers(nil)
            case "link": controller.showLinkEditor()
            case "shapes": controller.presentSheet { dismiss in ShapeGalleryView { _ in dismiss() } }
            case "print": controller.ppPrintSettings(nil)
            case "settings": SettingsWindowController.show()
            case "collaborate":
                DispatchQueue.main.asyncAfter(deadline: .now() + (defaults.bool(forKey: "PPCollaborationDemo") ? 1.6 : 0)) {
                    controller.showCollaborate()
                }
            default: break
            }
            if let menu = defaults.string(forKey: "PPToolbarMenu") {
                // Opening a menu blocks, so only its contents are printed.
                let kinds: [String: ToolbarMenu] = ["layouts": .applyLayout, "zoom": .zoom, "lines": .lines]
                if let kind = kinds[menu] { print("PPToolbarMenu: \(ToolbarMenus.make(kind, controller: controller).items.map(\.title))") }
            }
            if defaults.bool(forKey: "PPPresent") || defaults.bool(forKey: "PPPresenterView") {
                controller.startSlideshow(fromBeginning: false, presenterView: defaults.bool(forKey: "PPPresenterView"))
                if let show = SlideshowController.current {
                    // `-PPFreezeMotion 0.5` stops transitions and animations halfway; `-PPAdvance 2` presses Next twice.
                    let freeze = defaults.double(forKey: "PPFreezeMotion")
                    if freeze > 0 { show.frozenProgress = freeze }
                    for _ in 0..<defaults.integer(forKey: "PPAdvance") { show.next() }
                }
            }
            if defaults.bool(forKey: "PPMotionPanel") { controller.showSidebar(.motion) }
            if defaults.bool(forKey: "PPThemeBuilder") {
                controller.controller.openThemeBuilder()
                if defaults.bool(forKey: "PPThemeColors") { controller.showSidebar(.themeColors) }
            }
            // `-PPAddGuides YES` adds a vertical and a horizontal guide; `-PPCrop YES` crops the selected picture;
            // `-PPCellRange 0,0,1,2` selects table cells; `-PPEditCell 1,1` types into a cell.
            if defaults.bool(forKey: "PPAddGuides") {
                let size = controller.controller.presentation.slideSize
                controller.controller.setGuides([Guide(orientation: .vertical, position: size.width / 3), Guide(orientation: .horizontal, position: size.height * 0.75)])
            }
            // `-PPComments YES` adds a thread about the selected object, with a reply, and one about the slide;
            // `-PPCommentDraft YES` opens Insert ▸ Comment.
            if defaults.bool(forKey: "PPComments"), let slideID = controller.controller.currentSlideID {
                let editor = controller.controller
                if let thread = editor.addComment("Can we make this bigger?", about: editor.selectedElementIDs.first, onSlide: slideID) {
                    editor.replyToComment(thread, text: "Sure, I’ll fix it.")
                }
                editor.addComment("Love this slide.", about: nil, onSlide: slideID)
            }
            if defaults.bool(forKey: "PPCommentDraft") { controller.ppInsertComment(nil) }
            if defaults.bool(forKey: "PPCollaborationDemo") {
                if defaults.string(forKey: "PPCollaborationDemoRole") == "commenter" {
                    CollaborationDemo.startCommenting()
                } else {
                    CollaborationDemo.start(controller)
                }
            }
            // `-PPFind text` opens Find and replace looking for the text; `-PPFindNext 2` presses Next twice.
            if let text = defaults.string(forKey: "PPFind") {
                controller.findState.query = text
                controller.showFindReplace()
                for _ in 0..<defaults.integer(forKey: "PPFindNext") { controller.findNext(forward: true) }
            }
            if defaults.bool(forKey: "PPCrop"), let picture = controller.controller.selectedPicture {
                controller.canvas.beginCropping(picture.id)
                if let session = controller.canvas.cropping {
                    // Show a crop in progress: a little off the left and the top.
                    let visible = session.visible
                    controller.canvas.cropping?.visible = CGRect(x: visible.width * 0.15, y: visible.height * 0.1, width: visible.width * 0.85,
                                                                 height: visible.height * 0.9)
                }
            }
            if let text = defaults.string(forKey: "PPCellRange"), let table = controller.controller.selectedTableElement {
                let numbers = text.split(separator: ",").compactMap { Int($0) }
                if numbers.count == 4 {
                    controller.controller.tableSelection = TableCellRange(firstRow: numbers[0], firstColumn: numbers[1], lastRow: numbers[2], lastColumn: numbers[3])
                    controller.refreshState()
                    controller.canvas.needsDisplay = true
                }
                _ = table
            }
            if let text = defaults.string(forKey: "PPEditCell"), let table = controller.controller.selectedTableElement {
                let numbers = text.split(separator: ",").compactMap { Int($0) }
                if numbers.count == 2 { controller.canvas.beginEditingCell(table.id, row: numbers[0], column: numbers[1], at: nil) }
            }
            if defaults.bool(forKey: "PPGridView") { controller.setGridView(true) }
            if defaults.bool(forKey: "PPShowAbout"), let appMenu = NSApp.mainMenu?.items.first?.submenu {
                appMenu.performActionForItem(at: appMenu.indexOfItem(withTitle: "About PuggleSlides"))
            }
            // `-PPCheckForUpdates YES` chooses PuggleSlides ▸ Check for Updates….
            if defaults.bool(forKey: "PPCheckForUpdates") { UpdateController.shared.checkForUpdates(in: controller.window) }
        }
        let settle = defaults.bool(forKey: "PPCollaborationDemo") ? 5.0 : defaults.string(forKey: "PPPopover") != nil ? 3.6 : 2.5
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
            let presenter = defaults.bool(forKey: "PPPresenterView") ? NSApp.windows.first { $0 is PresenterPanel && $0.isVisible } : nil
            let slideshow = presenter ?? NSApp.windows.first { $0 is SlideshowWindow && $0.isVisible }
            guard let documentWindow = openedWindow?.window ?? NSApp.windows.first(where: { $0.windowController is DocumentWindowController }),
                  case let about = NSApp.windows.first(where: { $0.windowController is AboutWindowController && $0.isVisible }),
                  case let panel = defaults.bool(forKey: "PPSnapshotPanel") ? documentWindow.childWindows?.first : nil,
                  case let update = NSApp.windows.first(where: { $0.windowController is UpdateWindowController && $0.isVisible }),
                  case let window = update ?? SettingsWindowController.visibleWindow ?? slideshow ?? about ?? panel ?? documentWindow else {
                print("PPSnapshot: no document window")
                NSApp.terminate(nil)
                return
            }
            // `-PPBehind colors` (or dark) puts a window of the app's own under the pictured one, so the glass has
            // something to show through that isn't the desktop.
            let behind = defaults.string(forKey: "PPBehind").map { backdrop($0, below: window) }
            // The window server needs a moment to draw it.
            DispatchQueue.main.asyncAfter(deadline: .now() + (behind == nil ? 0 : 0.5)) {
                print("PPSnapshot: window=\(window.frame.size)")
                if let png = picture(of: window, behind: behind) {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                    try? png.write(to: url)
                    print("PPSnapshot: \(url.path)")
                    // `-PPSnapshotPrint YES` also prints the picture, to be saved from outside the app's container.
                    if defaults.bool(forKey: "PPSnapshotPrint") { print("PPSnapshotData: " + png.base64EncodedString()) }
                }
                // Exit directly: quitting normally would wait on any open sheet or unsaved-changes prompt.
                NSApp.presentationOptions = []
                fflush(stdout)
                exit(0)
            }
        }
    }

    // MARK: Snapshots

    /// A window of colors (or near black), a little larger than `window` and just under it.
    private static func backdrop(_ kind: String, below window: NSWindow) -> NSWindow {
        let frame = window.frame.insetBy(dx: -200, dy: -200)
        let behind = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        behind.isReleasedWhenClosed = false
        behind.level = window.level
        let colors: [Color] = kind == "dark" ? [Color(white: 0.05), Color(white: 0.2)] : [.orange, .pink, .purple, .blue, .teal, .green]
        behind.contentView = NSHostingView(rootView: LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        behind.setFrame(frame, display: true)
        behind.order(.below, relativeTo: window.windowNumber)
        return behind
    }

    /// A PNG of `window` as it shows, with the app's sheets, panels and popovers over it, drawn by the window server (through
    /// the CoreGraphics window list functions, looked up at run time: they're deprecated, but a debug build may still use
    /// them). With a backdrop behind it (`-PPBehind`), what's on screen down to the backdrop is pictured, the only way
    /// the window server draws what shows through the glass, and only where the backdrop covers. Without one, just the
    /// app's windows are composited. Either way, nothing else on the screen is in the picture. Failing both, the window's
    /// views draw themselves.
    private static func picture(of window: NSWindow, behind: NSWindow?) -> Data? {
        // This app's windows on screen, front to back, where the window server has them (it runs down from the top of the
        // main screen): those over `window`, then `window`. AppKit's own list leaves out some, an alert's panel among them.
        let all = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let mine = all.compactMap { info -> (number: Int, frame: CGRect)? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == getpid(), let number = info[kCGWindowNumber as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else {
                return nil
            }
            return (number, frame)
        }
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        if let index = mine.firstIndex(where: { $0.number == window.windowNumber }) {
            let base = mine[index]
            let shown = mine[..<index].filter { $0.number != behind?.windowNumber && $0.frame.intersects(base.frame) } + [base]
            var area = shown.reduce(base.frame) { $0.union($1.frame) }
            if let behind, let backdrop = mine.first(where: { $0.number == behind.windowNumber }) { area = area.intersection(backdrop.frame) }
            // Unframed (no shadows), at full resolution.
            let options: UInt32 = 1 << 0 | 1 << 3
            var image: CGImage?
            if behind != nil {
                typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                if let symbol = dlsym(handle, "CGWindowListCreateImage") {
                    // On screen from the topmost of them down (kCGWindowListOptionOnScreenBelowWindow | IncludingWindow).
                    image = unsafeBitCast(symbol, to: Create.self)(area, 1 << 2 | 1 << 3, UInt32(shown[0].number), options)?.takeRetainedValue()
                }
            } else {
                typealias Create = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
                var identifiers = shown.map { UnsafeRawPointer(bitPattern: UInt($0.number)) }
                let array = identifiers.withUnsafeMutableBufferPointer { CFArrayCreate(nil, $0.baseAddress, $0.count, nil) }
                if let array, let symbol = dlsym(handle, "CGWindowListCreateImageFromArray") {
                    image = unsafeBitCast(symbol, to: Create.self)(area, array, options)?.takeRetainedValue()
                }
            }
            if let image { return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) }
        }
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        print("PPSnapshot: drawn by the window's views")
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}

/// `-PPCollaborationDemo YES` (with `-PPStandInCloud YES`) shares the window's presentation on the stand-in "iCloud"
/// with two people, who open it, edit and comment, for screenshots of a shared presentation. With
/// `-PPCollaborationDemoRole commenter`, someone else shares a presentation with this Mac's person to comment on.
/// `-PPDemoOffline YES` then takes this Mac offline, to show a shared presentation while iCloud can't be reached.
enum CollaborationDemo {
    static let ana = StandInPerson(Collaborator(id: "ana@example.com", name: "Ana Lopez", address: "ana@example.com"))
    static let ben = StandInPerson(Collaborator(id: "ben@example.com", name: "Ben Carter", address: "ben@example.com"))

    static func start(_ controller: DocumentWindowController) {
        guard let document = controller.presentationDocument else { return }
        // Made now, so the stand-in knows their names before they're invited.
        _ = (ana, ben)
        PresentationCollaboration.noticeDelay = 3
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Puggle product launch.pptx")
        document.save(to: url, ofType: PresentationFormat.pptx.typeIdentifier, for: .saveAsOperation) { _ in
            MainActor.assumeIsolated {
                CollaborationController.shared.share(document, in: controller, access: .invited, permission: .edit) { _ in
                    guard let id = document.collaboration?.id else { return }
                    let service = CollaborationController.shared.service
                    service.invite("ana@example.com", permission: .edit, to: id) { result in
                        if case let .success(sharing) = result { document.collaboration?.sharingUpdated(sharing) }
                    }
                    service.invite("ben@example.com", permission: .comment, to: id) { result in
                        if case let .success(sharing) = result { document.collaboration?.sharingUpdated(sharing) }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        ana.join(id)
                        ben.join(id)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        ana.edit { presentation in
                            guard let slide = presentation.slides.first, let index = slide.elements.firstIndex(where: { $0.shape?.text != nil }) else { return }
                            presentation.slides[0].elements[index].shape?.text = TextBody("Updated by Ana")
                        }
                        if let slide = ben.presentation.slides.first?.id { ben.comment("Can we add the launch date here?", onSlide: slide) }
                    }
                    goOfflineIfAsked()
                }
            }
        }
    }

    /// Ben shares a deck with this Mac's person, to comment on, and with Ana, to edit; it opens in a window of its own.
    static func startCommenting() {
        let id = ben.share(title: "Ben’s launch plan", presentation: SampleContent.make(),
                           with: [(StandInCloud.me, .comment), (ana.person, .edit)])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let entry = CollaborationController.shared.sharedWithMe.first(where: { $0.id == id }) else { return }
            CollaborationController.shared.openShared(entry)
            DebugLaunchOptions.openedWindow = NSApp.windows.compactMap { $0.windowController as? DocumentWindowController }
                .first { $0.presentationDocument?.sharedCopy?.id == id }
            ana.join(id)
        }
        goOfflineIfAsked()
    }

    private static func goOfflineIfAsked() {
        guard UserDefaults.standard.bool(forKey: "PPDemoOffline") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { StandInCloud.shared.isReachable = false }
    }
}
#endif

extension View {
    /// `-PPPopover <name>` opens that popover once its button is on screen, for screenshots. Does nothing in a release build.
    func debugPopover(_ name: String, open: @escaping () -> Void) -> some View {
        #if DEBUG
        task {
            guard UserDefaults.standard.string(forKey: "PPPopover") == name else { return }
            try? await Task.sleep(for: .seconds(1.6))
            open()
        }
        #else
        self
        #endif
    }
}

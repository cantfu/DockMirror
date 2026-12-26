import SwiftUI
import AppKit
import CoreGraphics

private let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")

private enum ProjectLinks {
    static let repository = URL(string: "https://github.com/cantfu/DockMirror")!
    static let donationPage = URL(string: "https://github.com/cantfu/DockMirror/blob/main/DONATE.md")!
}

func screenIdentifier(_ screen: NSScreen) -> UInt32 {
    (screen.deviceDescription[screenNumberKey] as? NSNumber)?.uint32Value ?? 0
}

@main
struct DockMirrorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var model = DockModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            Image(systemName: "dock.rectangle")
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuBarContent: View {
    @ObservedObject var model: DockModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dock Mirror")
                .font(.headline)
            Text(model.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            Toggle("自动隐藏", isOn: $model.autoHide)
            Toggle("避开系统 Dock", isOn: $model.avoidSystemDock)
            Toggle("图标缩放", isOn: $model.magnification)
            Divider()
            Button { model.openDonationPage() } label: {
                Label("赞赏支持", systemImage: "heart.fill")
            }
            Button("打开设置…") { model.openSettings() }
            Button("重新载入屏幕") { model.reloadScreens() }
            Divider()
            Button("退出 Dock Mirror") { NSApplication.shared.terminate(nil) }
        }
        .padding(8)
        .frame(width: 230)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = DockModel.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }
}

struct ScreenInfo: Identifiable, Hashable {
    let id: UInt32
    let name: String
    let detail: String
    let isMain: Bool
}

@MainActor
final class DockHoverState: ObservableObject {
    @Published var hoveredItemID: String?
}

@MainActor
final class DockModel: ObservableObject {
    static let shared = DockModel()

    private static let itemsKey = "dockItems"
    private static let screenSelectionKey = "selectedDisplayIDs"

    @Published var autoHide = UserDefaults.standard.object(forKey: "autoHide") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(autoHide, forKey: "autoHide")
            updateWindowPresentation()
        }
    }
    @Published var avoidSystemDock = UserDefaults.standard.object(forKey: "avoidSystemDock") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(avoidSystemDock, forKey: "avoidSystemDock")
            updateSystemDockDisplay()
            ensureVisibleSelection()
            refreshWindows()
        }
    }
    @Published var magnification = UserDefaults.standard.object(forKey: "magnification") as? Bool ?? true {
        didSet { UserDefaults.standard.set(magnification, forKey: "magnification") }
    }
    @Published var iconSize = UserDefaults.standard.object(forKey: "iconSize") as? Double ?? 48 {
        didSet {
            UserDefaults.standard.set(iconSize, forKey: "iconSize")
            updateWindowFrames()
        }
    }
    @Published var showRunningIndicator = UserDefaults.standard.object(forKey: "showRunningIndicator") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showRunningIndicator, forKey: "showRunningIndicator") }
    }
    @Published var items: [DockItem] = DockModel.loadItems() {
        didSet {
            saveItems()
            refreshRunningItems()
        }
    }
    @Published var availableScreens: [ScreenInfo] = []
    @Published var selectedDisplayIDs: Set<UInt32> = DockModel.loadSelectedDisplayIDs()
    @Published var runningItemIDs: Set<String> = []
    @Published var draggedItemID: String?
    @Published var draggedScreenID: UInt32?
    @Published var itemFramesByScreen: [UInt32: [String: CGRect]] = [:]
    @Published private(set) var nativeDockDisplayID: UInt32?

    private var windowControllers: [UInt32: DockWindowController] = [:]
    private var screenObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var dockDisplayTimer: Timer?
    private var settingsWindowController: SettingsWindowController?
    private var hasPersistedScreenSelection = UserDefaults.standard.object(forKey: screenSelectionKey) != nil
    private var iconCache: [String: NSImage] = [:]
    private var dragStartPointerX: CGFloat?
    private var hasMovedDuringDrag = false
    private var suppressNextClick = false

    var statusText: String {
        if availableScreens.isEmpty {
            return "正在检测显示屏"
        }
        let visibleSelectionCount = selectedDisplayIDs.reduce(into: 0) { count, displayID in
            if !avoidSystemDock || displayID != nativeDockDisplayID {
                count += 1
            }
        }
        let suffix = avoidSystemDock && nativeDockDisplayID != nil ? " · 已避开系统 Dock" : ""
        return "显示 \(visibleSelectionCount) / \(availableScreens.count) 个屏幕\(suffix)"
    }

    func start() {
        updateAvailableScreens()
        updateSystemDockDisplay()
        if !hasPersistedScreenSelection {
            selectedDisplayIDs = defaultSelectedDisplayIDs()
            hasPersistedScreenSelection = true
            persistSelectedDisplayIDs()
        }
        ensureVisibleSelection()
        observeWorkspaceApplications()
        refreshRunningItems()
        refreshWindows()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateAvailableScreens()
                self?.refreshWindows()
            }
        }
        dockDisplayTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateSystemDockDisplay()
            }
        }
    }

    func stop() {
        if let observer = screenObserver { NotificationCenter.default.removeObserver(observer) }
        screenObserver = nil
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers.removeAll()
        dockDisplayTimer?.invalidate()
        dockDisplayTimer = nil
        windowControllers.values.forEach { $0.close() }
        windowControllers.removeAll()
    }

    func reloadScreens() {
        updateAvailableScreens()
        updateSystemDockDisplay()
        ensureVisibleSelection()
        refreshWindows()
    }

    func updateAvailableScreens() {
        let mainID = NSScreen.main.map(screenIdentifier)
        availableScreens = NSScreen.screens.map { screen in
            let id = screenIdentifier(screen)
            let size = "(Int(screen.frame.width)) × (Int(screen.frame.height))"
            return ScreenInfo(
                id: id,
                name: screen.localizedName,
                detail: size,
                isMain: id == mainID
            )
        }
    }

    func defaultSelectedDisplayIDs() -> Set<UInt32> {
        if availableScreens.count <= 1 {
            return []
        }
        let nonDockScreens = availableScreens.filter { $0.id != nativeDockDisplayID }
        if !nonDockScreens.isEmpty {
            return Set(nonDockScreens.map(\.id))
        }
        return Set(availableScreens.filter { !$0.isMain }.map(\.id))
    }

    func setScreenEnabled(_ displayID: UInt32, enabled: Bool) {
        if enabled {
            selectedDisplayIDs.insert(displayID)
        } else {
            selectedDisplayIDs.remove(displayID)
        }
        persistSelectedDisplayIDs()
        refreshWindows()
    }

    func refreshWindows() {
        updateSystemDockDisplay()
        syncWindowControllers()
    }

    private func ensureVisibleSelection() {
        guard avoidSystemDock,
              let nativeDockDisplayID,
              !availableScreens.isEmpty else { return }

        let availableIDs = Set(availableScreens.map(\.id))
        let nonDockIDs = availableIDs.subtracting([nativeDockDisplayID])
        let selectedIDs = selectedDisplayIDs.intersection(availableIDs)
        guard !nonDockIDs.isEmpty,
              selectedIDs.intersection(nonDockIDs).isEmpty else { return }

        let fallbackID = availableScreens.first(where: { $0.id != nativeDockDisplayID && $0.isMain })?.id
            ?? availableScreens.first(where: { $0.id != nativeDockDisplayID })?.id
        guard let fallbackID else { return }
        selectedDisplayIDs = [fallbackID]
        persistSelectedDisplayIDs()
    }

    private func syncWindowControllers() {
        let screensByID = Dictionary(uniqueKeysWithValues: NSScreen.screens.map { (screenIdentifier($0), $0) })
        let desiredIDs = Set(screensByID.keys.filter { displayID in
            selectedDisplayIDs.contains(displayID)
                && (!avoidSystemDock || displayID != nativeDockDisplayID)
        })

        let obsoleteIDs = windowControllers.keys.filter { !desiredIDs.contains($0) }
        for displayID in obsoleteIDs {
            windowControllers[displayID]?.close()
            windowControllers.removeValue(forKey: displayID)
            itemFramesByScreen.removeValue(forKey: displayID)
        }

        for displayID in desiredIDs {
            guard let screen = screensByID[displayID] else { continue }
            if let controller = windowControllers[displayID] {
                controller.update(screen: screen, iconSize: iconSize, autoHide: autoHide)
            } else {
                let controller = DockWindowController(screen: screen, model: self)
                controller.showWindow(nil)
                windowControllers[displayID] = controller
            }
        }
    }

    private func updateWindowFrames() {
        for (displayID, controller) in windowControllers {
            guard let screen = NSScreen.screens.first(where: { screenIdentifier($0) == displayID }) else { continue }
            controller.update(screen: screen, iconSize: iconSize, autoHide: autoHide)
        }
    }

    private func updateWindowPresentation() {
        windowControllers.values.forEach { $0.updatePresentation(autoHide: autoHide) }
    }

    private func updateSystemDockDisplay() {
        let nextDisplayID = SystemDockDetector.displayID(on: NSScreen.screens)
        guard let nextDisplayID else {
            if nativeDockDisplayID == nil {
                nativeDockDisplayID = NSScreen.main.map(screenIdentifier)
                ensureVisibleSelection()
            }
            return
        }
        guard nativeDockDisplayID != nextDisplayID else { return }
        nativeDockDisplayID = nextDisplayID
        ensureVisibleSelection()
        syncWindowControllers()
    }

    func openSettings() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(model: self)
        }
        settingsWindowController?.showWindow(nil)
        settingsWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openDonationPage() {
        NSWorkspace.shared.open(ProjectLinks.donationPage)
    }

    private func observeWorkspaceApplications() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification
        ]

        workspaceObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshRunningItems()
                }
            }
        }
    }

    private func refreshRunningItems() {
        let runningApplications = NSWorkspace.shared.runningApplications
        let runningBundleIdentifiers = Set(runningApplications.compactMap(\.bundleIdentifier))
        let runningPaths = Set(runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })

        runningItemIDs = Set(items.compactMap { item in
            if let bundleIdentifier = item.bundleIdentifier,
               runningBundleIdentifiers.contains(bundleIdentifier) {
                return item.id
            }
            if let path = item.path, runningPaths.contains(URL(fileURLWithPath: path).standardizedFileURL.path) {
                return item.id
            }
            return nil
        })
    }

    func icon(for item: DockItem) -> NSImage? {
        guard let url = item.resolvedURL else { return nil }
        let key = url.path
        if let cached = iconCache[key] {
            return cached
        }
        let image = NSWorkspace.shared.icon(forFile: key)
        iconCache[key] = image
        return image
    }

    func moveItem(_ draggedID: String, before targetID: String) {
        guard draggedID != targetID,
              let sourceIndex = items.firstIndex(where: { $0.id == draggedID }),
              let targetIndex = items.firstIndex(where: { $0.id == targetID }) else { return }
        let insertionIndex = targetIndex > sourceIndex ? targetIndex - 1 : targetIndex
        guard insertionIndex != sourceIndex else { return }
        withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.82)) {
            let moved = items.remove(at: sourceIndex)
            items.insert(moved, at: insertionIndex)
        }
    }

    func moveItem(_ draggedID: String, to targetIndex: Int) {
        guard let sourceIndex = items.firstIndex(where: { $0.id == draggedID }) else { return }
        let clampedTarget = max(0, min(targetIndex, items.count - 1))
        guard sourceIndex != clampedTarget else { return }
        withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.82)) {
            let moved = items.remove(at: sourceIndex)
            items.insert(moved, at: min(clampedTarget, items.count))
        }
    }

    func moveItemToEnd(_ draggedID: String) {
        guard let sourceIndex = items.firstIndex(where: { $0.id == draggedID }), sourceIndex != items.count - 1 else { return }
        withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.82)) {
            let moved = items.remove(at: sourceIndex)
            items.append(moved)
        }
    }

    func updateItemFrames(screenID: UInt32, frames: [String: CGRect]) {
        if itemFramesByScreen[screenID] != frames {
            itemFramesByScreen[screenID] = frames
        }
    }

    func updateDrag(itemID: String, screenID: UInt32, startX: CGFloat, locationX: CGFloat) {
        let frames = itemFramesByScreen[screenID] ?? [:]
        guard frames[itemID] != nil else { return }

        if draggedItemID != itemID || draggedScreenID != screenID {
            draggedItemID = itemID
            draggedScreenID = screenID
            dragStartPointerX = startX
            hasMovedDuringDrag = false
        }

        guard let dragStartPointerX else { return }
        let currentX = locationX
        if abs(locationX - dragStartPointerX) > 4 {
            hasMovedDuringDrag = true
        }

        let orderedX = frames.values.map(\.minX).sorted()
        guard let firstX = orderedX.first else { return }
        let slotWidth: CGFloat
        if orderedX.count > 1 {
            slotWidth = max(1, orderedX[1] - orderedX[0])
        } else {
            slotWidth = max(1, frames[itemID]?.width ?? 1)
        }
        let targetIndex = Int(floor((currentX - firstX) / slotWidth))
        moveItem(itemID, to: targetIndex)
    }

    func endDrag() {
        if hasMovedDuringDrag {
            suppressNextClick = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                suppressNextClick = false
            }
        }
        draggedItemID = nil
        draggedScreenID = nil
        dragStartPointerX = nil
        hasMovedDuringDrag = false
    }

    func activate(_ item: DockItem) {
        if suppressNextClick {
            suppressNextClick = false
            return
        }
        launch(item)
    }

    private func launch(_ item: DockItem) {
        guard let url = item.resolvedURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
            Task { @MainActor in
                self.refreshRunningItems()
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            refreshRunningItems()
        }
    }

    func addApplication() {
        let panel = NSOpenPanel()
        panel.title = "添加应用到 Dock"
        panel.message = "选择一个 .app 应用"
        panel.prompt = "添加"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let bundle = Bundle(url: url)
        let title = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let bundleIdentifier = bundle?.bundleIdentifier
        let normalizedPath = url.standardizedFileURL.path
        guard !items.contains(where: { $0.path == normalizedPath }) else { return }

        items.append(DockItem(
            id: "custom-\(UUID().uuidString)",
            title: title,
            bundleIdentifier: bundleIdentifier,
            path: normalizedPath,
            symbol: "app.fill",
            tintName: "blue"
        ))
    }

    func removeItem(_ itemID: String) {
        items.removeAll { $0.id == itemID }
    }

    func resetItemsToDefaults() {
        items = DockItem.defaults
    }

    private static func loadItems() -> [DockItem] {
        guard let data = UserDefaults.standard.data(forKey: itemsKey),
              let decoded = try? JSONDecoder().decode([DockItem].self, from: data),
              !decoded.isEmpty else {
            return DockItem.defaults
        }
        return decoded
    }

    private func saveItems() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: Self.itemsKey)
    }

    private static func loadSelectedDisplayIDs() -> Set<UInt32> {
        guard let values = UserDefaults.standard.array(forKey: screenSelectionKey) as? [NSNumber] else {
            return []
        }
        return Set(values.map(\.uint32Value))
    }

    private func persistSelectedDisplayIDs() {
        UserDefaults.standard.set(selectedDisplayIDs.map { NSNumber(value: $0) }, forKey: Self.screenSelectionKey)
    }
}

struct DockItem: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let bundleIdentifier: String?
    let path: String?
    let symbol: String
    let tintName: String

    var tint: Color {
        switch tintName {
        case "orange": return .orange
        case "green": return .green
        case "yellow": return .yellow
        case "pink": return .pink
        case "gray": return .gray
        case "purple": return .purple
        default: return .blue
        }
    }

    static let defaults: [DockItem] = [
        DockItem(id: "finder", title: "访达", bundleIdentifier: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app", symbol: "face.smiling", tintName: "blue"),
        DockItem(id: "safari", title: "Safari", bundleIdentifier: "com.apple.Safari", path: "/Applications/Safari.app", symbol: "safari", tintName: "orange"),
        DockItem(id: "terminal", title: "终端", bundleIdentifier: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app", symbol: "terminal", tintName: "green"),
        DockItem(id: "notes", title: "备忘录", bundleIdentifier: "com.apple.Notes", path: "/System/Applications/Notes.app", symbol: "note.text", tintName: "yellow"),
        DockItem(id: "music", title: "音乐", bundleIdentifier: "com.apple.Music", path: "/System/Applications/Music.app", symbol: "music.note", tintName: "pink"),
        DockItem(id: "settings", title: "设置", bundleIdentifier: "com.apple.systempreferences", path: "/System/Applications/System Settings.app", symbol: "gearshape.fill", tintName: "gray")
    ]

    var resolvedURL: URL? {
        if let bundleIdentifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) { return url }
        if let path, FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        return nil
    }

}

private enum SystemDockDetector {
    static func displayID(on screens: [NSScreen]) -> UInt32? {
        guard !screens.isEmpty else { return nil }

        let windows = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []

        let dockWindows = windows.compactMap { window -> (rect: CGRect, area: CGFloat, layer: Int)? in
            guard isDockWindow(window),
                  let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let rawBounds = window[kCGWindowBounds as String] else {
                return nil
            }
            let bounds = rawBounds as! CFDictionary
            guard let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width > 100,
                  rect.height > 20 else {
                return nil
            }
            return (rect, rect.width * rect.height, layer)
        }
        .sorted { lhs, rhs in
            if lhs.layer != rhs.layer { return lhs.layer > rhs.layer }
            return lhs.area > rhs.area
        }

        for dockWindow in dockWindows {
            let center = CGPoint(x: dockWindow.rect.midX, y: dockWindow.rect.midY)
            for screen in screens {
                let displayID = screenIdentifier(screen)
                if CGDisplayBounds(CGDirectDisplayID(displayID)).contains(center) {
                    return displayID
                }
            }
        }

        return nil
    }

    private static func isDockWindow(_ window: [String: Any]) -> Bool {
        if let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
           NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock" {
            return true
        }

        // The owner name is localized on macOS. Keep the names as a fallback
        // for systems where the process metadata is unavailable.
        let owner = window[kCGWindowOwnerName as String] as? String
        return owner == "Dock" || owner == "程序坞"
    }
}

@MainActor
final class DockWindowController: NSWindowController {
    private weak var model: DockModel?
    private var screen: NSScreen
    private let hoverState = DockHoverState()

    init(screen: NSScreen, model: DockModel) {
        self.screen = screen
        self.model = model
        let window = NSPanel(
            contentRect: Self.frame(
                for: screen,
                iconSize: model.iconSize,
                useFullFrame: model.nativeDockDisplayID != screenIdentifier(screen)
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = false
        window.alphaValue = model.autoHide ? 0.08 : 1
        super.init(window: window)
        window.contentView = NSHostingView(rootView: DockPanel(model: model, hoverState: hoverState, screenID: screenIdentifier(screen)) { [weak window, weak model] hovering in
            guard let window, let model else { return }
            window.alphaValue = !model.autoHide || hovering ? 1 : 0.08
        })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        guard let window else { return }
        let useFullFrame = model?.nativeDockDisplayID != screenIdentifier(screen)
        window.setFrame(Self.frame(for: screen, iconSize: model?.iconSize ?? 48, useFullFrame: useFullFrame), display: true)
        window.orderFrontRegardless()
    }

    func update(screen: NSScreen, iconSize: Double, autoHide: Bool) {
        self.screen = screen
        let useFullFrame = model?.nativeDockDisplayID != screenIdentifier(screen)
        window?.setFrame(Self.frame(for: screen, iconSize: iconSize, useFullFrame: useFullFrame), display: true)
        updatePresentation(autoHide: autoHide)
        window?.orderFrontRegardless()
    }

    func updatePresentation(autoHide: Bool) {
        window?.alphaValue = autoHide ? 0.08 : 1
    }

    private static func frame(for screen: NSScreen, iconSize: Double, useFullFrame: Bool) -> NSRect {
        let height = max(78, iconSize + 30)
        let availableFrame = useFullFrame ? screen.frame : screen.visibleFrame
        let width = min(max(320, iconSize * 7.2), availableFrame.width - 32)
        return NSRect(
            x: availableFrame.midX - width / 2,
            y: availableFrame.minY + 12,
            width: width,
            height: height
        )
    }
}

private struct DockItemFramePreferenceKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct DockPanel: View {
    @ObservedObject var model: DockModel
    @ObservedObject var hoverState: DockHoverState
    let screenID: UInt32
    let onHover: (Bool) -> Void

    private var coordinateSpaceName: String {
        "dock-\(screenID)"
    }

    var body: some View {
        HStack(spacing: 9) {
            ForEach(model.items) { item in
                DockItemButton(
                    item: item,
                    model: model,
                    screenID: screenID,
                    hoverState: hoverState,
                    isHovered: hoverState.hoveredItemID == item.id
                )
                    .opacity(model.draggedItemID == item.id && model.draggedScreenID == screenID ? 0.55 : 1)
                    .contextMenu {
                        Button("在 Finder 中显示") { model.reveal(item) }
                        Divider()
                        Button("从 Dock 移除", role: .destructive) { model.removeItem(item.id) }
                    }
                    .background(GeometryReader { proxy in
                        Color.clear.preference(
                            key: DockItemFramePreferenceKey.self,
                            value: [item.id: proxy.frame(in: .named(coordinateSpaceName))]
                        )
                    })
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 18, y: 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.82), value: model.items)
        .coordinateSpace(name: coordinateSpaceName)
        .onPreferenceChange(DockItemFramePreferenceKey.self) { frames in
            model.updateItemFrames(screenID: screenID, frames: frames)
        }
        .onContinuousHover(coordinateSpace: .named(coordinateSpaceName)) { phase in
            let nextID: String?
            switch phase {
            case .active(let location):
                nextID = model.itemFramesByScreen[screenID]?.first { _, frame in
                    frame.insetBy(dx: -6, dy: -6).contains(location)
                }?.key
            case .ended:
                nextID = nil
            }

            guard hoverState.hoveredItemID != nextID else { return }
            withAnimation(.easeOut(duration: 0.12)) {
                hoverState.hoveredItemID = nextID
            }
        }
        .onHover(perform: onHover)
    }
}

struct DockItemButton: View {
    let item: DockItem
    @ObservedObject var model: DockModel
    let screenID: UInt32
    @ObservedObject var hoverState: DockHoverState
    let isHovered: Bool

    var body: some View {
        Button {
            model.activate(item)
        } label: {
            VStack(spacing: 2) {
                Group {
                    if let icon = model.icon(for: item) {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: item.symbol)
                            .font(.system(size: model.iconSize * 0.46, weight: .medium))
                            .foregroundStyle(item.tint)
                    }
                }
                .frame(width: effectiveSize, height: effectiveSize)
                .scaleEffect(isHovered && model.magnification ? 1.18 : 1)
                if model.showRunningIndicator && model.runningItemIDs.contains(item.id) {
                    Circle().fill(.white.opacity(0.9)).frame(width: 4, height: 4)
                } else {
                    Circle().fill(.clear).frame(width: 4, height: 4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title)
        .simultaneousGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("dock-\(screenID)"))
                .onChanged { value in
                    model.updateDrag(
                        itemID: item.id,
                        screenID: screenID,
                        startX: value.startLocation.x,
                        locationX: value.location.x
                    )
                }
                .onEnded { _ in
                    model.endDrag()
                }
        )
    }

    private var effectiveSize: CGFloat {
        CGFloat(model.iconSize)
    }

}

@MainActor
final class SettingsWindowController: NSWindowController {
    init(model: DockModel) {
        let view = SettingsView(model: model)
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 700),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Dock Mirror 设置"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

struct SettingsView: View {
    @ObservedObject var model: DockModel

    var body: some View {
        Form {
            Section {
                if model.availableScreens.isEmpty {
                    Text("没有检测到显示屏")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.availableScreens) { screen in
                        Toggle(isOn: Binding(
                            get: { model.selectedDisplayIDs.contains(screen.id) },
                            set: { model.setScreenEnabled(screen.id, enabled: $0) }
                        )) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(screen.name)
                                    if screen.isMain {
                                        Text("主屏幕")
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(.secondary.opacity(0.15), in: Capsule())
                                    }
                                }
                                Text(screen.isMain ? "系统 Dock 常见所在屏幕 · \(screen.detail)" : screen.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack {
                        Button("仅选择非主屏幕") { model.selectNonMainScreens() }
                        Button("全部取消") { model.deselectAllScreens() }
                    }
                    .buttonStyle(.link)
                }
            } header: {
                Label("显示屏幕", systemImage: "display.2")
            } footer: {
                Text("默认只选择非主屏幕，并自动避开系统 Dock 所在屏幕。你可以按需勾选或取消任意显示屏。")
            }

            Toggle("自动避开系统 Dock", isOn: $model.avoidSystemDock)
                .help("系统 Dock 移动到其他屏幕时，Dock Mirror 会同步调整")

            Section {
                HStack {
                    Text("图标大小")
                    Slider(value: $model.iconSize, in: 36...72, step: 2)
                    Text("\(Int(model.iconSize))")
                        .monospacedDigit()
                        .frame(width: 28, alignment: .trailing)
                }
                Toggle("自动隐藏", isOn: $model.autoHide)
                Toggle("图标悬停缩放", isOn: $model.magnification)
                Toggle("显示运行状态指示点", isOn: $model.showRunningIndicator)
            } header: {
                Label("外观", systemImage: "paintbrush")
            }

            Section {
                ForEach(model.items) { item in
                    HStack(spacing: 10) {
                        if let icon = model.icon(for: item) {
                            Image(nsImage: icon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 28, height: 28)
                        } else {
                            Image(systemName: item.symbol)
                                .frame(width: 28, height: 28)
                                .foregroundStyle(item.tint)
                        }
                        Text(item.title)
                        Spacer()
                        Button(role: .destructive) { model.removeItem(item.id) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("从 Dock 移除")
                    }
                }
                HStack {
                    Button { model.addApplication() } label: {
                        Label("添加应用…", systemImage: "plus.circle.fill")
                    }
                    Spacer()
                    Button("恢复默认") { model.resetItemsToDefaults() }
                        .buttonStyle(.link)
                }
                Text("也可以直接在 Dock 上拖拽图标排序，右键图标可以移除应用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Label("Dock 项目", systemImage: "square.grid.2x2")
            }

            Section {
                HStack(spacing: 12) {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(.pink)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("支持 Dock Mirror")
                            .fontWeight(.medium)
                        Text("如果这个项目对你有帮助，可以在 GitHub 页面扫码赞赏。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button { model.openDonationPage() } label: {
                    Label("打开 GitHub 赞赏页面", systemImage: "arrow.up.right.square")
                }
            } header: {
                Label("赞赏支持", systemImage: "heart")
            }

            Section {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("原生多屏窗口")
                            .fontWeight(.medium)
                        Text("每个已选择的显示屏拥有独立 Dock，可跨 Spaces 显示")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Label("运行状态", systemImage: "info.circle")
            }
        }
        .formStyle(.grouped)
        .padding(16)
        .frame(width: 560, height: 700)
    }
}

extension DockModel {
    func selectNonMainScreens() {
        selectedDisplayIDs = Set(availableScreens.filter { !$0.isMain }.map(\.id))
        persistSelectedDisplayIDs()
        refreshWindows()
    }

    func deselectAllScreens() {
        selectedDisplayIDs.removeAll()
        persistSelectedDisplayIDs()
        refreshWindows()
    }

    func reveal(_ item: DockItem) {
        guard let url = item.resolvedURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

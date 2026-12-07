import AppKit
import Combine
import SwiftUI
import BarkCore

// The centered panel opens empty for a new destination or with the current URL
// selected for editing. As a child window, it follows the browser when it moves.
@MainActor final class AddressBarController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let model: ChromiumSidebarModel
    private var panel: AddressBarPanel?
    private var field: NSTextField?
    private var icon: NSImageView?
    private var searchHint: NSTextField?
    private var displayedIcon: AddressBarIcon?
    private weak var parent: NSWindow?
    private var suggestionsObserver: AnyCancellable?
    private var iconObserver: AnyCancellable?
    private var openedAt: Date?
    private var scrim: AddressBarScrim?
    private static let fieldHeight: CGFloat = 64
    static let rowHeight: CGFloat = 50

    init(model: ChromiumSidebarModel) { self.model = model }

    var isVisible: Bool { panel?.isVisible == true }

    func show(over window: NSWindow?) {
        guard let window, window.isVisible else {
            model.cancelAddressEditing()
            return
        }
        let panel = self.panel ?? makePanel()
        if parent !== window {
            parent?.removeChildWindow(panel)
            if let parent { NotificationCenter.default.removeObserver(self, name: nil, object: parent) }
            parent = window
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(parentChanged(_:)), name: name, object: window)
            }
        }
        field?.stringValue = model.address
        model.clearSuggestions()
        // Start with recently used open tabs; typing narrows to matches.
        model.requestSuggestions(for: "")
        updateIcon()
        position(panel)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        openedAt = Date()
        showScrim(in: window)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field?.currentEditor()?.selectAll(nil)
    }

    func close(returnFocus: Bool = true) {
        stopWatchingInputWindow()
        guard let panel, panel.isVisible else { return }
        model.cancelAddressEditing()
        model.send("suggest", text: "")  // Stops any running history query.
        model.clearSuggestions()
        hideScrim()
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if returnFocus, let parent, parent.isVisible { parent.makeKeyAndOrderFront(nil) }
    }

    func tearDown() {
        stopWatchingInputWindow()
        if let parent { NotificationCenter.default.removeObserver(self, name: nil, object: parent) }
        if let panel { parent?.removeChildWindow(panel); panel.orderOut(nil); panel.delegate = nil }
        suggestionsObserver = nil
        iconObserver = nil
        scrim?.removeFromSuperview(); scrim = nil
        field?.delegate = nil
        panel = nil; field = nil; icon = nil; searchHint = nil; displayedIcon = nil; parent = nil
    }

    private func makePanel() -> AddressBarPanel {
        let panel = AddressBarPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 56),
                                    styleMask: [.borderless], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }

        panel.appearance = NSAppearance(named: .darkAqua)
        let background = NSView()
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor(srgbRed: 0.09, green: 0.085, blue: 0.085, alpha: 1).cgColor
        background.layer?.cornerRadius = 12
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1
        background.layer?.borderColor = NSColor(white: 0.30, alpha: 1).cgColor

        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false

        let field = NSTextField()
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 19, weight: .medium)
        field.textColor = .labelColor
        field.placeholderString = "Search or Enter URL…"
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Search or enter URL")
        field.toolTip = "Press Tab in the empty field for browser actions"
        field.delegate = self

        let searchHint = NSTextField(labelWithString: "")
        searchHint.font = .systemFont(ofSize: 13, weight: .medium)
        searchHint.textColor = .secondaryLabelColor
        searchHint.lineBreakMode = .byTruncatingTail
        searchHint.isHidden = true
        searchHint.setContentCompressionResistancePriority(.required, for: .horizontal)
        searchHint.setContentHuggingPriority(.required, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [icon, field, searchHint])
        row.orientation = .horizontal
        row.spacing = 12
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(row)

        let list = NSHostingView(rootView: AddressSuggestionList(model: model) { [weak self] suggestion in
            self?.open(suggestion)
        })
        list.sizingOptions = []
        list.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(list)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 24),
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -24),
            row.centerYAnchor.constraint(equalTo: background.topAnchor, constant: Self.fieldHeight / 2),
            list.topAnchor.constraint(equalTo: background.topAnchor, constant: Self.fieldHeight),
            list.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        panel.contentView = background
        self.panel = panel
        self.field = field
        self.icon = icon
        self.searchHint = searchHint
        suggestionsObserver = model.$suggestions.dropFirst().sink { [weak self] items in
            // @Published fires before the value is stored; lay out next turn.
            DispatchQueue.main.async { self?.resize(rows: items.count) }
        }
        iconObserver = model.objectWillChange.sink { [weak self] in
            // Read after @Published has stored the new text, selection, or favicon.
            DispatchQueue.main.async { self?.updateIcon() }
        }
        updateIcon()
        return panel
    }

    private func updateIcon() {
        if let searchHint {
            let hint = model.addressSearchHint
            searchHint.stringValue = hint ?? ""
            searchHint.isHidden = hint == nil
        }
        guard let icon else { return }
        let next = model.addressBarIcon
        guard next != displayedIcon else { return }
        displayedIcon = next
        switch next {
        case .favicon(let encoded):
            icon.symbolConfiguration = nil
            icon.contentTintColor = nil
            icon.image = FaviconCache.image(encoded)
            icon.setAccessibilityLabel("Website icon")
        case .command(let symbol):
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Browser action")
            icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
            icon.contentTintColor = .secondaryLabelColor
            icon.setAccessibilityLabel("Browser action")
        case .globe, .search:
            let label = next == .search ? "Search" : "Open address"
            icon.image = NSImage(systemSymbolName: next == .search ? "magnifyingglass" : "globe", accessibilityDescription: label)
            icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
            icon.contentTintColor = .secondaryLabelColor
            icon.setAccessibilityLabel(label)
        }
    }

    private func listHeight(rows: Int) -> CGFloat {
        rows == 0 ? 0 : CGFloat(min(rows, 5)) * Self.rowHeight + AddressSuggestionList.padding * 2 + 1
    }

    private func resize(rows: Int) {
        guard let panel, panel.isVisible else { return }
        position(panel, rows: rows)
    }

    func open(_ suggestion: AddressSuggestion) {
        let disposition = model.addressDisposition
        close()
        model.openSuggestion(suggestion, in: disposition)
    }

    // Dims the browser window's content under the bar. The scrim is a plain
    // subview of the window's content view (where Chromium also attaches the
    // sidebar), so it follows the window's rounded corners and resizing, and
    // it ignores clicks: clicking the page still dismisses the bar.
    private func showScrim(in window: NSWindow) {
        guard let content = window.contentView else { return }
        let scrim = self.scrim ?? AddressBarScrim()
        self.scrim = scrim
        if scrim.superview !== content {
            scrim.removeFromSuperview()
            scrim.frame = content.bounds
            scrim.autoresizingMask = [.width, .height]
            scrim.alphaValue = 0
        }
        // Keep it above Chromium's views, which may have been added since.
        content.addSubview(scrim, positioned: .above, relativeTo: nil)
        scrim.generation += 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            scrim.animator().alphaValue = 1
        }
    }

    private func hideScrim() {
        guard let scrim, scrim.superview != nil else { return }
        scrim.generation += 1
        let generation = scrim.generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            scrim.animator().alphaValue = 0
        }, completionHandler: { [weak scrim] in
            // Reopening during the fade-out keeps the scrim in place.
            MainActor.assumeIsolated {
                guard let scrim, scrim.generation == generation else { return }
                scrim.removeFromSuperview()
            }
        })
    }

    // The field stays centered in the window; suggestions extend below it.
    private func position(_ panel: NSPanel, rows: Int? = nil) {
        guard let parent else { return }
        let frame = parent.frame
        let width = min(764, max(1, frame.width - 32))
        let height = min(Self.fieldHeight + listHeight(rows: rows ?? model.suggestions.count), max(Self.fieldHeight, frame.height - 48))
        let top = max(frame.midY + Self.fieldHeight / 2, frame.minY + height + 16)
        panel.setFrame(NSRect(x: frame.midX - width / 2, y: top - height, width: width, height: height), display: true)
    }

    @objc private func parentChanged(_ notification: Notification) {
        guard let panel, panel.isVisible else { return }
        position(panel)
    }

    // When Chromium asks to edit an existing tab's address, it can briefly
    // reclaim key focus as that tab finishes opening.
    func windowDidResignKey(_ notification: Notification) {
        let type = NSApp.currentEvent?.type
        let clicked = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
        let justOpened = openedAt.map { Date().timeIntervalSince($0) < 1.5 } ?? false
        if model.editingAddress, model.addressDisposition == .currentTab,
           !clicked && justOpened, let panel, panel.isVisible, NSApp.isActive {
            DispatchQueue.main.async { [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                panel.makeKey()
                if panel.firstResponder !== self.field?.currentEditor() { panel.makeFirstResponder(self.field) }
            }
            return
        }
        // The emoji picker and dictation host their UI in a window of this
        // app, which takes key status while the user picks or speaks. Their
        // input still lands in the field, so the bar stays open for them.
        if !clicked, NSApp.isActive {
            DispatchQueue.main.async { [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                if let key = NSApp.keyWindow, key === panel || self.isSystemInputWindow(key) {
                    self.watchInputWindow()
                    return
                }
                self.close(returnFocus: false)
            }
            return
        }
        close(returnFocus: false)
    }

    private var inputWindowObservers: [NSObjectProtocol] = []

    /// A window AppKit shows for text input (emoji & symbols, dictation, input
    /// method candidates), as opposed to a browser window, menu or bubble.
    private func isSystemInputWindow(_ window: NSWindow) -> Bool {
        if window === parent || window is AddressBarPanel { return false }
        let name = NSStringFromClass(type(of: window))
        if name.contains("NativeWidget") || name.contains("Browser") { return false }  // Chromium windows.
        if window.styleMask.contains(.titled) { return false }
        return true
    }

    /// While an input window is key, closes the bar once focus moves on to
    /// anything other than the bar or another input window.
    private func watchInputWindow() {
        guard inputWindowObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let check: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { self?.stopWatchingInputWindow(); return }
                if let key = NSApp.keyWindow, key === panel || self.isSystemInputWindow(key) { return }
                self.close(returnFocus: false)
            }
        }
        inputWindowObservers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main, using: check),
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: check),
        ]
    }

    private func stopWatchingInputWindow() {
        for observer in inputWindowObservers { NotificationCenter.default.removeObserver(observer) }
        inputWindowObservers = []
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        model.address = field.stringValue
        model.selectedSuggestion = nil
        model.requestSuggestions(for: field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.insertTab(_:)), control.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            control.stringValue = "> "
            model.address = control.stringValue
            model.selectedSuggestion = nil
            model.requestSuggestions(for: control.stringValue)
            return true
        }
        if command == #selector(NSResponder.moveDown(_:)) || command == #selector(NSResponder.moveUp(_:)) {
            guard !model.suggestions.isEmpty else { return false }
            model.moveSuggestionSelection(by: command == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
            return true
        }
        if command == #selector(NSResponder.insertNewline(_:)) {
            if let index = model.selectedSuggestion, model.suggestions.indices.contains(index) {
                open(model.suggestions[index])
                return true
            }
            let text = control.stringValue
            // Action-only input never leaks into a web search when no command matches.
            if CommandBarSelection.isActionQuery(text) { NSSound.beep(); return true }
            let disposition = model.addressDisposition
            close()
            model.submitAddress(text, in: disposition)
            return true
        }
        if command == #selector(NSResponder.cancelOperation(_:)) {
            close()
            return true
        }
        return false
    }
}

private struct AddressSuggestionList: View {
    static let padding: CGFloat = 6
    @ObservedObject var model: ChromiumSidebarModel
    let open: (AddressSuggestion) -> Void

    var body: some View {
        if !model.suggestions.isEmpty {
            VStack(spacing: 0) {
                Divider().padding(.horizontal, 12)
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(model.suggestions.enumerated()), id: \.element.listID) { index, suggestion in
                                Button { open(suggestion) } label: {
                                    AddressSuggestionRow(suggestion: suggestion, selected: model.selectedSuggestion == index)
                                }
                                .buttonStyle(.plain)
                                .frame(height: AddressBarController.rowHeight)
                                .id(suggestion.listID)
                                .onHover { if $0 { model.selectedSuggestion = index } }
                            }
                        }
                    }
                    .onChange(of: model.selectedSuggestion) { index in
                        if let index, model.suggestions.indices.contains(index) {
                            scroll.scrollTo(model.suggestions[index].listID)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, Self.padding)
            }
        }
    }
}

private struct AddressSuggestionRow: View {
    let suggestion: AddressSuggestion
    let selected: Bool
    private var icon: NSImage? { suggestion.faviconValid == false ? nil : FaviconCache.image(suggestion.favicon) }
    private var action: String {
        if suggestion.isTab { return "Switch to Tab" }
        if suggestion.isCommand { return "Run Action" }
        if suggestion.kind == "history" { return "History" }
        return suggestion.kind == "search" ? "Search" : "Open Address"
    }
    var body: some View {
        HStack(spacing: 9) {
            Group {
                if let icon { Image(nsImage: icon).resizable().scaledToFit() }
                else {
                    Image(systemName: suggestion.symbol ?? (suggestion.isCommand ? "command" : suggestion.kind == "history" ? "clock" : suggestion.kind == "search" ? "magnifyingglass" : "globe"))
                }
            }
            .frame(width: 15, height: 15)
            .frame(width: 24, height: 24)
            .background(selected && icon != nil ? Color.white : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            Text(suggestion.title.isEmpty ? suggestion.url : suggestion.title)
                .font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            Text(action)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(selected ? 1 : 0.58))
                .lineLimit(1)
            Image(systemName: "arrow.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? Color.black.opacity(0.6) : Color.white.opacity(0.65))
                .frame(width: 24, height: 24)
                .background(selected ? Color.white : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
        }
        .foregroundStyle(.white.opacity(selected ? 1 : 0.8))
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(selected ? Color(red: 0.24, green: 0.27, blue: 0.23) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .help([suggestion.space, suggestion.isCommand ? suggestion.detail : suggestion.url].compactMap { $0 }.joined(separator: " · "))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor final class AddressBarScrim: NSView {
    var generation = 0
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor final class AddressBarPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

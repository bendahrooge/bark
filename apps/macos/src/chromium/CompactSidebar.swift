import AppKit
import SwiftUI

/// The compact sidebar: an icon-only rail in place of the full sidebar.
/// Favorites, pinned and open tabs show as favicon chips; the sidebar
/// controls, the address field and Space switching collapse into buttons.
struct CompactSidebarRail: View {
    @ObservedObject var model: ChromiumSidebarModel
    var floating = false

    private var favorites: [ChromiumTab] { model.isIncognito ? [] : model.snapshot.favorites ?? [] }
    private var pinned: [ChromiumTab] { model.snapshot.sidebarTabs.filter(\.pinned) }
    private var unpinned: [ChromiumTab] { model.snapshot.sidebarTabs.filter { !$0.pinned } }

    var body: some View {
        VStack(spacing: 6) {
            RailButton(symbol: "text.line.first.and.arrowtriangle.forward", label: "Expand sidebar (⌃⌘S)") {
                model.send("toggleCompactSidebar")
            }
            RailButton(symbol: "magnifyingglass", label: "Search or enter address (⌘L)") {
                model.activateAddress()
            }
            if !model.isIncognito { spaceMenu }
            RailDivider()
            ScrollView(.vertical) {
                VStack(spacing: 6) {
                    ForEach(favorites) { RailTabChip(model: model, tab: $0, isFavorite: true) }
                    if !favorites.isEmpty && !(pinned.isEmpty && unpinned.isEmpty) { RailDivider() }
                    ForEach(pinned) { RailTabChip(model: model, tab: $0) }
                    if !pinned.isEmpty && !unpinned.isEmpty { RailDivider() }
                    ForEach(unpinned) { RailTabChip(model: model, tab: $0) }
                    RailButton(symbol: "plus", label: "New tab (⌘T)", filled: true) { model.send("new") }
                }.frame(maxWidth: .infinity).padding(.bottom, 10)
            }.scrollIndicators(.never)
        }
        .padding(.top, floating ? 6 : 2)
        // Docked pages already add a 7 pt gutter on the trailing side.
        .padding(.leading, floating ? 0 : 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .contain).accessibilityLabel("Compact sidebar")
    }

    private var spaceMenu: some View {
        Menu {
            ForEach(model.snapshot.spaces) { space in
                Button((space.active ? "✓ " : "") + space.displayName) { model.requestSpaceSelection(space) }
            }
        } label: {
            Image(systemName: "square.grid.2x2").font(.system(size: 14, weight: .medium))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: RailTabChip.size, height: RailTabChip.size)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.07)))
        .disabled(model.switchingSpaceProfile)
        .help(model.activeSpaceName).accessibilityLabel("Switch space")
    }
}

private struct RailDivider: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 34, height: 1).padding(.vertical, 2)
            .accessibilityHidden(true)
    }
}

private struct RailButton: View {
    let symbol: String
    let label: String
    var filled = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: RailTabChip.size, height: RailTabChip.size)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.11 : filled ? 0.07 : 0)))
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .help(label).accessibilityLabel(label)
    }
}

private struct RailTabChip: View {
    static let size: CGFloat = 40
    @ObservedObject var model: ChromiumSidebarModel
    let tab: ChromiumTab
    var isFavorite = false
    @State private var hovered = false

    var body: some View {
        ZStack {
            if tab.active {
                SidebarSelectionBackground(tint: model.theme.accent, cornerRadius: 11)
            } else {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.11 : 0.06))
            }
            Group {
                if !tab.isBlank, let icon = tab.faviconImage { Image(nsImage: icon).resizable().scaledToFit() }
                else { Image(systemName: "globe").font(.system(size: 13)).foregroundStyle(.secondary) }
            }.frame(width: 16, height: 16)
        }
        .frame(width: Self.size, height: Self.size)
        .overlay(alignment: .bottom) {
            TabBadgeSlot(tab: tab, accent: model.theme.accent, small: true).offset(y: 4)
        }
        .overlay(alignment: .topTrailing) {
            if tab.loading { TabLoadingDot().padding(5) }
            else if tab.muted == true || tab.audible == true {
                Image(systemName: tab.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 8)).foregroundStyle(.secondary).padding(4)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .opacity(tab.isElsewhere ? 0.45 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture { model.select(tab) }
        .onHover { hovered = $0 }
        .overlay { MiddleClickCatcher { model.close(tab) } }
        .help(tab.isElsewhere ? tab.displayTitle + " — open in another window. Click to move it here." : tab.displayTitle)
        .accessibilityElement().accessibilityLabel(tab.displayTitle).accessibilityAddTraits(.isButton)
        .accessibilityValue([tab.active ? "Selected" : nil, isFavorite ? "Favorite" : tab.pinned ? "Pinned" : nil,
                             tab.loading ? "Loading" : nil].compactMap { $0 }.joined(separator: ". "))
        .accessibilityAction { model.select(tab) }
        .contextMenu {
            if !tab.isBlank { Button("Copy Link") { model.copyLink(tab) } }
            Button(tab.muted == true ? "Unmute tab" : "Mute tab") { model.send("mute", id: tab.id) }
            if !model.isIncognito {
                if isFavorite {
                    Button("Remove from Favorites") { model.send("moveTab", id: tab.id, metadata: ["zone": "unpinned", "before": ""]) }
                } else {
                    Button("Add to Favorites") { model.send("moveTab", id: tab.id, metadata: ["zone": "favorites", "before": ""]) }
                    Button(tab.pinned ? "Unpin tab" : "Pin tab") { model.send("pin", id: tab.id) }
                }
            }
            Button("Move to New Window") { model.send("detachTab", id: tab.id) }
            Divider()
            Button(tab.closeLabel) { model.close(tab) }
        }
    }
}

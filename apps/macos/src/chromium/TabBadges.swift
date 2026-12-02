import Foundation
import SwiftUI

// A meeting the page of a calendar tab shows. Chromium reads these from the
// page itself every half minute; times are milliseconds since 1970.
struct ChromiumCalendarEvent: Decodable, Equatable {
    let start: Double
    let end: Double
    let title: String
    var startDate: Date { Date(timeIntervalSince1970: start / 1000) }
    var endDate: Date { Date(timeIntervalSince1970: end / 1000) }
}

/// What a tab's page says needs attention: unread messages counted in its
/// title, or a meeting about to start on its calendar.
enum TabBadge: Equatable {
    case count(Int)
    case dot
    case event(label: String, title: String)

    var text: String? {
        switch self {
        case .count(let count): return count > 99 ? "99+" : String(count)
        case .dot: return nil
        case .event(let label, _): return label
        }
    }
    var accessibilityText: String {
        switch self {
        case .count(let count): return count == 1 ? "1 unread" : "\(count) unread"
        case .dot: return "Unread"
        case .event(let label, let title): return title.isEmpty ? "Meeting " + label : title + " " + label
        }
    }

    // How long ahead a meeting shows, and how long it says "now" once started.
    static let eventLead: TimeInterval = 60 * 60
    static let eventGrace: TimeInterval = 5 * 60

    /// The badge for a tab at a moment. A pin whose session is closed keeps an
    /// old title, so it shows none.
    static func of(_ tab: ChromiumTab, at now: Date) -> TabBadge? {
        guard tab.sessionClosed != true, !tab.isBlank else { return nil }
        if let event = nextEvent(tab.calendarEvents ?? [], at: now) { return event }
        return unread(title: tab.title, url: tab.url)
    }

    static func nextEvent(_ events: [ChromiumCalendarEvent], at now: Date) -> TabBadge? {
        // A meeting that has just begun wins over the next one.
        if let started = events.filter({ $0.startDate <= now && now < $0.endDate &&
                                         now.timeIntervalSince($0.startDate) < eventGrace })
            .max(by: { $0.start < $1.start }) {
            return .event(label: "now", title: started.title)
        }
        guard let next = events.filter({ $0.startDate > now && $0.startDate.timeIntervalSince(now) <= eventLead })
            .min(by: { $0.start < $1.start }) else { return nil }
        let minutes = max(1, Int((next.startDate.timeIntervalSince(now) / 60).rounded(.up)))
        return .event(label: minutes >= 60 ? "in 1h" : "in \(minutes)m", title: next.title)
    }

    /// Reads an unread count from a page title: "(3) Discord",
    /// "Inbox (1,204) - name@example.com - Gmail", "[2] Forum".
    static func unread(title: String, url: String) -> TabBadge? {
        let text = title.trimmingCharacters(in: .whitespaces)
        for pattern in [#"^\((\d[\d,.]{0,8})\+?\)\s"#, #"^\[(\d[\d,.]{0,8})\]\s"#,
                        #"^[^()\-–—|]{1,40}\((\d[\d,.]{0,8})\+?\)\s*[-–—|]"#] {
            guard let match = text.range(of: pattern, options: .regularExpression) else { continue }
            let digits = text[match].drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "," || $0 == "." }
            guard let count = Int(digits.filter(\.isNumber)), count > 0 else { return nil }
            return .count(count)
        }
        // Slack marks unread channels with a leading asterisk and mentions
        // with an exclamation mark, without a count.
        if URL(string: url)?.host == "app.slack.com", text.hasPrefix("* ") || text.hasPrefix("! ") { return .dot }
        return nil
    }
}

/// The pill a tab's badge is drawn as.
struct TabBadgeView: View {
    let badge: TabBadge
    var accent: Color
    var small = false

    var body: some View {
        Group {
            if let text = badge.text {
                Text(text)
                    .font(.system(size: small ? 9 : 10, weight: .semibold).monospacedDigit())
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, small ? 4 : 6).frame(height: small ? 13 : 16)
                    .background(Capsule().fill(fill))
                    .foregroundStyle(.white)
            } else {
                Circle().fill(fill).frame(width: 7, height: 7)
            }
        }
        .help(badge.accessibilityText)
        .allowsHitTesting(false)
        .accessibilityElement().accessibilityLabel(badge.accessibilityText)
    }
    private var fill: Color {
        if case .event = badge { return accent }
        return Color(nsColor: .systemRed)
    }
}

/// Shows a tab's badge, recomputed each minute so a meeting counts down
/// without Chromium sending anything new.
struct TabBadgeSlot: View {
    let tab: ChromiumTab
    var accent: Color
    var small = false

    var body: some View {
        if tab.calendarEvents?.isEmpty == false {
            TimelineView(.everyMinute) { context in
                if let badge = TabBadge.of(tab, at: context.date) { TabBadgeView(badge: badge, accent: accent, small: small) }
            }
        } else if let badge = TabBadge.of(tab, at: Date()) {
            TabBadgeView(badge: badge, accent: accent, small: small)
        }
    }
}

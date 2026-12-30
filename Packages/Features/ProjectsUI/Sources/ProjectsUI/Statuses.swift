import AppKit
import DesignSystem
import ProjectKit
import SwiftUI
import UniformTypeIdentifiers

/// Where a thread stands, as an icon: coloured dots are kept for models, so
/// a status never reads as a lab and a lab never reads as a status.
struct StatusIcon: View {
    var state: ThreadState
    var size: CGFloat = 11

    var body: some View {
        Group {
            if state == .working {
                ProgressView().controlSize(.mini).scaleEffect(0.8)
            } else {
                Image(systemName: Self.symbol(state))
                    .font(Theme.ui(size, .semibold))
                    .foregroundStyle(Self.color(state))
            }
        }
        .frame(width: Theme.scaled(size + 3), height: Theme.scaled(size + 3))
        .help(Self.label(state))
        .accessibilityLabel(Self.label(state))
    }

    static func symbol(_ state: ThreadState) -> String {
        switch state {
        case .waitingOnYou: return "exclamationmark.bubble.fill"
        case .ready: return "checkmark.seal.fill"
        case .working: return "circle.dotted"
        case .idle: return "pause.circle"
        case .resolved: return "checkmark.circle"
        }
    }

    /// The short word a chip shows: "Needs you", "Ready", "Working".
    static func label(_ state: ThreadState) -> String {
        switch state {
        case .waitingOnYou: return "Needs you"
        case .ready: return "Ready"
        case .working: return "Working"
        case .idle: return "Idle"
        case .resolved: return "Resolved"
        }
    }

    static func color(_ state: ThreadState) -> Color {
        switch state {
        case .waitingOnYou: return Theme.needsYou
        case .ready: return Theme.accent
        case .working: return Theme.busy
        case .idle: return Theme.textTertiary
        case .resolved: return Theme.textTertiary
        }
    }
}

/// A status icon with its word, tinted, for chips and headers.
struct StatusLabel: View {
    var state: ThreadState

    var body: some View {
        HStack(spacing: 4) {
            StatusIcon(state: state, size: 10)
            Text(StatusIcon.label(state))
                .font(Theme.ui(10.5, .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(StatusIcon.color(state))
        .padding(.leading, 4)
        .padding(.trailing, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(StatusIcon.color(state).opacity(0.12)))
        .fixedSize()
    }
}

/// The Finder icon for a path, or for its kind when the file isn't on this
/// Mac (a path from another machine, or one that was moved): a folder icon
/// for a folder, a JSON icon for a .json file, never a blank page.
enum FileIcon {
    /// Icons by path. Looking one up touches the disk and asks Launch
    /// Services, which is too slow to do on every redraw of a chip.
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        return cache
    }()

    static func image(for path: String, folder: Bool = false) -> NSImage {
        let key = "\(folder ? 1 : 0)\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image = lookUp(path, folder: folder)
        cache.setObject(image, forKey: key)
        return image
    }

    private static func lookUp(_ path: String, folder: Bool) -> NSImage {
        let expanded = (path as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: expanded) {
            return NSWorkspace.shared.icon(forFile: expanded)
        }
        if folder { return NSWorkspace.shared.icon(for: .folder) }
        let ext = (path as NSString).pathExtension
        let type = ext.isEmpty ? nil : UTType(filenameExtension: ext)
        return NSWorkspace.shared.icon(for: type ?? .data)
    }
}

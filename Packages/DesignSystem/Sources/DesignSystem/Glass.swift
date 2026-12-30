import AppKit
import SwiftUI

// MARK: - Glass
//
// macOS 26 draws floating controls in Liquid Glass: a lens that bends and
// tints what is behind it rather than a flat blur. OpenConvoy uses it for the
// things that float over the window (the search palette, the message box,
// banners) and puts the sidebar on the desktop-tinted sidebar material, as
// Apple's own apps and Claude and Codex do.
//
// Two gates keep older setups working:
//
// - `#if compiler(>=6.2)`: `glassEffect` only exists in the macOS 26 SDK,
//   which ships with Swift 6.2 (Xcode 26). A build with an older toolchain,
//   such as Command Line Tools for macOS 15, compiles the fallback alone.
// - `#available(macOS 26, *)`: the app still runs on macOS 14 and 15, where
//   the same views draw on a vibrant `NSVisualEffectView` material instead.

/// An `NSVisualEffectView`: the system's frosted materials, which also tint
/// with the desktop picture when they blend with what is behind the window.
public struct VisualEffectBackground: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blending: NSVisualEffectView.BlendingMode
    public var emphasized: Bool

    public init(_ material: NSVisualEffectView.Material,
                blending: NSVisualEffectView.BlendingMode = .withinWindow,
                emphasized: Bool = false) {
        self.material = material
        self.blending = blending
        self.emphasized = emphasized
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .followsWindowActiveState
        update(view)
        return view
    }

    public func updateNSView(_ view: NSVisualEffectView, context: Context) { update(view) }

    private func update(_ view: NSVisualEffectView) {
        view.material = material
        view.blendingMode = blending
        view.isEmphasized = emphasized
    }
}

/// Switches for the glass, app-wide.
public enum GlassSettings {
    /// Draws the frosted fallback even on macOS 26. The `--snapshot`
    /// harnesses set it: `cacheDisplay` cannot draw Liquid Glass, and a
    /// window holding a large piece of it comes out black.
    @MainActor public static var forceFallback = false
}

/// How strongly a glass surface separates itself from what is behind it.
public enum GlassProminence: Sendable {
    /// Floating panels and the message box: clear glass with a light wash.
    case regular
    /// Small controls over busy content, such as a banner: more frost.
    case thick
}

extension View {
    /// Draws this view on glass in `shape`: Liquid Glass on macOS 26, and a
    /// vibrant frosted material with a hairline edge and a soft shadow before
    /// it. `tint` washes the glass in a colour, as for a selected control.
    public func glassSurface<S: InsettableShape>(
        in shape: S,
        prominence: GlassProminence = .regular,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(GlassSurface(shape: shape, prominence: prominence, tint: tint, interactive: interactive))
    }

    /// `glassSurface` in a continuous rounded rectangle.
    public func glassSurface(
        cornerRadius: CGFloat,
        prominence: GlassProminence = .regular,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        glassSurface(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                     prominence: prominence, tint: tint, interactive: interactive)
    }

    /// The sidebar's background: the system sidebar material, which lets the
    /// desktop show through faintly, under a wash of the theme's chrome colour
    /// so the warm palette still reads.
    public func sidebarGlass() -> some View {
        background {
            ZStack {
                VisualEffectBackground(.sidebar, blending: .behindWindow)
                Theme.chrome.opacity(0.55)
            }
            .ignoresSafeArea()
        }
    }
}

private struct GlassSurface<S: InsettableShape>: ViewModifier {
    var shape: S
    var prominence: GlassProminence
    var tint: Color?
    var interactive: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), !GlassSettings.forceFallback {
            content.glassEffect(glass, in: shape)
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private var glass: Glass {
        var glass: Glass = .regular
        if let tint {
            glass = glass.tint(tint)
        } else if prominence == .thick {
            glass = glass.tint(Theme.surface.opacity(0.35))
        }
        return interactive ? glass.interactive() : glass
    }
    #endif

    private func fallback(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    VisualEffectBackground(prominence == .thick ? .hudWindow : .popover)
                    Theme.surface.opacity(prominence == .thick ? 0.55 : 0.35)
                    if let tint { tint.opacity(0.18) }
                }
                .clipShape(shape)
            }
            .overlay { shape.strokeBorder(Theme.glassEdge, lineWidth: 0.75) }
            .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
    }
}

/// Groups glass surfaces that sit close together, so on macOS 26 they blend
/// and morph into each other as one piece of glass. A plain stack before.
public struct GlassGroup<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: Content

    public init(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), !GlassSettings.forceFallback {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

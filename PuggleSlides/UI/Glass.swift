import AppKit
import SwiftUI

/// PuggleSlides' glass: Liquid Glass on macOS 26 and later, and frosted glass (a system material with a lit edge) before
/// that. It's for the window around the slides, its controls and what floats over it; slides, speaker notes and whatever
/// else is read or typed stay on solid surfaces, and slideshows and presenter view have none of it. With Reduce
/// Transparency on, it's all solid.
enum GlassLook {
    /// Whether this is Liquid Glass. `-PPFrostedGlass YES` shows a debug build as earlier versions of macOS do.
    static var isLiquid: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PPFrostedGlass") { return false }
        #endif
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

extension View {
    /// A pane of glass behind a control or a floating note, in a shape. `tint` colors it, and `interactive` glass
    /// answers the pointer where it's Liquid Glass. A window that isn't in front loses Liquid Glass's tint, so nothing
    /// that has to be read counts on it: give that a fill of its own over the glass.
    @ViewBuilder func glass(in shape: some InsettableShape, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *), GlassLook.isLiquid {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background {
                ZStack {
                    shape.fill(.regularMaterial)
                    if let tint { shape.fill(tint.opacity(0.85)) }
                    shape.strokeBorder(.white.opacity(0.3), lineWidth: 0.5)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.12), radius: 5, y: 1.5)
            }
        }
    }
}

/// What a window is made of: what's behind it shows through, softened, under a wash of its own color. A window without a
/// title bar rounds its corners with `cornerRadius`.
struct WindowBackdrop: View {
    var wash = Color(nsColor: Theme.canvas).opacity(0.55)
    var solid = Color(nsColor: Theme.canvas)
    var cornerRadius: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency

    var body: some View {
        if reducesTransparency {
            solid
        } else {
            BehindWindowBlur(cornerRadius: cornerRadius).overlay(wash)
        }
    }
}

private struct BehindWindowBlur: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        if cornerRadius > 0 { view.maskImage = Self.mask(cornerRadius) }
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    /// The blur is drawn behind the window, where a layer's corners don't clip it: this stretches to its size.
    private static func mask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// A pane of glass by itself, for AppKit's views to sit on.
struct GlassPane: View {
    let cornerRadius: CGFloat

    var body: some View {
        Color.clear.glass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// A view showing `content` behind AppKit views, sized by its constraints alone.
    static func host(_ content: some View) -> NSView {
        let view = NSHostingView(rootView: content)
        view.sizingOptions = []
        view.safeAreaRegions = []
        return view
    }
}

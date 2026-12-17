import AppKit
import SwiftUI

// Let the native NSPopover supply Liquid Glass on newer macOS and the system
// frosted background on older releases. Use semantic fills, not nested materials.
private struct PanelSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    let raised: Bool

    func body(content: Content) -> some View {
        let solid = reduceTransparency || contrast == .increased
        content.background {
            shape.fill(Color(nsColor: .controlBackgroundColor).opacity(solid ? 1 : 0.82))
                .shadow(color: .black.opacity(raised && !solid ? 0.12 : 0), radius: 5, y: 2)
        }
        .overlay {
            if solid { shape.strokeBorder(Color(nsColor: .separatorColor)).allowsHitTesting(false) }
        }
    }
}

extension View {
    func floatingCard() -> some View {
        modifier(PanelSurface(shape: RoundedRectangle(cornerRadius: 16), raised: true))
    }

    fileprivate func actionSurface() -> some View {
        modifier(PanelSurface(shape: Circle(), raised: false))
    }
}

struct PanelIconButton: View {
    let label: String
    let symbol: String
    var hint: String? = nil
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(role == .destructive ? Color(nsColor: .systemRed) : nil)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(hint ?? label)
        .accessibilityLabel(label)
    }
}

struct ReleaseLinkIcon: View {
    @Environment(\.monitorLocalization) private var l10n
    var body: some View {
        let label = l10n.text("settings.openReleases")
        Link(destination: ProjectInfo.releases) {
            Label(label, systemImage: "tag")
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .help(label)
        .accessibilityLabel(label)
    }
}

enum PanelPage: String {
    case builds, history, settings

    var symbol: String {
        switch self {
        case .builds: "hammer.fill"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

struct PanelActions: View {
    @Environment(\.monitorLocalization) private var l10n
    @Binding var page: PanelPage

    var body: some View {
        HStack(spacing: 8) {
            if page == .builds {
                PanelIconButton(label: l10n.text("panel.history"), symbol: PanelPage.history.symbol) {
                    page = .history
                }
                .actionSurface()
                PanelIconButton(label: l10n.text("panel.settings"), symbol: PanelPage.settings.symbol) {
                    page = .settings
                }
                .actionSurface()
            } else {
                PanelIconButton(label: l10n.text("action.showBuilds"), symbol: "chevron.backward") {
                    page = .builds
                }
                .actionSurface()
            }

            PanelIconButton(label: l10n.text("action.quit"), symbol: "power", hint: l10n.text("help.quit"), role: .destructive) {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
            .actionSurface()
        }
    }
}

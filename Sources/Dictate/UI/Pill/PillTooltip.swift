import AppKit
import SwiftUI

@MainActor
final class PillTooltipController {
    private var panel: NSPanel?
    private var hoverTask: Task<Void, Never>?
    private var activeText: String?

    func schedule(text: String, anchorXInPill: CGFloat, pillFrame: CGRect, screenVisible: CGRect) {
        if activeText == text, panel?.isVisible == true { return }
        cancelPending()
        if panel?.isVisible == true {
            hideImmediately()
        }
        activeText = text
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_500))
            guard !Task.isCancelled, let self, self.activeText == text else { return }
            self.show(text: text, anchorXInPill: anchorXInPill, pillFrame: pillFrame, screenVisible: screenVisible)
        }
    }

    func hide() {
        cancelPending()
        activeText = nil
        hideImmediately()
    }

    private func cancelPending() {
        hoverTask?.cancel()
        hoverTask = nil
    }

    private func hideImmediately() {
        panel?.orderOut(nil)
    }

    private func show(text: String, anchorXInPill: CGFloat, pillFrame: CGRect, screenVisible: CGRect) {
        let hosting = NSHostingView(rootView: PillTooltipBubble(text: text))
        let fitting = hosting.fittingSize
        let size = CGSize(width: ceil(fitting.width), height: ceil(fitting.height))
        hosting.frame = CGRect(origin: .zero, size: size)

        let area = screenVisible.insetBy(dx: 8, dy: 8)
        let centerX = pillFrame.minX + anchorXInPill
        let x = max(area.minX, min(centerX - size.width / 2, area.maxX - size.width)).rounded()
        let gap: CGFloat = 8
        let aboveY = (pillFrame.maxY + gap).rounded()
        let belowY = (pillFrame.minY - size.height - gap).rounded()
        let y = (aboveY + size.height <= area.maxY) ? aboveY : max(area.minY, belowY)
        let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)

        let tooltipPanel: NSPanel
        if let existing = panel {
            tooltipPanel = existing
        } else {
            let created = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.appearance = NSAppearance(named: .darkAqua)
            created.isFloatingPanel = true
            created.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.hidesOnDeactivate = false
            created.ignoresMouseEvents = true
            created.animationBehavior = .none
            panel = created
            tooltipPanel = created
        }

        tooltipPanel.contentView = hosting
        tooltipPanel.setFrame(frame, display: true)
        tooltipPanel.alphaValue = 0
        tooltipPanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            tooltipPanel.animator().alphaValue = 1
        }
    }
}

private struct PillTooltipBubble: View {
    let text: String

    /// Long text (such as an error message) wraps at a fixed width instead of running off screen.
    private var wraps: Bool { text.count > 60 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: wraps ? 9 : 40, style: .continuous)
        Group {
            if wraps {
                Text(text)
                    .lineLimit(8)
                    .frame(width: 320, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(text)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            shape.fill(.black.opacity(0.84))
            shape.fill(
                LinearGradient(
                    colors: [.white.opacity(0.10), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.32), .white.opacity(0.10)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
        }
        .padding(2)
        .environment(\.colorScheme, .dark)
    }
}

import AppKit

enum PillLayout {
    static let canvas = CGSize(width: 392, height: 248)
    static let bar = CGSize(width: 308, height: 44)
    static let glowMargin: CGFloat = 36
    /// Extra height for the "→ App · Field" line under the compact listening bar.
    static let captionHeight: CGFloat = 16
    static let idleWideWidth: CGFloat = 268
    static var hostedCanvas: CGSize {
        CGSize(width: canvas.width + glowMargin * 2, height: canvas.height + glowMargin * 2)
    }

    static func size(for state: DictationState) -> CGSize {
        let width: CGFloat
        switch state {
        case .idle: width = 196
        case .listening: width = 308
        case .transcribing: width = 204
        case .completed: width = 268
        case .microphonePermission: width = 252
        case .error(let message):
            if message.count > 80 { return CGSize(width: canvas.width, height: 68) }
            return CGSize(width: bar.width, height: message.count > 28 ? 52 : bar.height)
        case .enhancing: width = 272
        case .promptReview: return canvas
        }
        return CGSize(width: width, height: bar.height)
    }

    static func listeningSize(
        characters: Int,
        expanded: Bool,
        compactStream: Bool = false,
        caption: Bool = false
    ) -> CGSize {
        if expanded { return CGSize(width: canvas.width, height: 162) }
        if compactStream { return CGSize(width: 296, height: bar.height + (caption ? captionHeight : 0)) }
        let width: CGFloat = characters > 0 ? canvas.width : 368
        return CGSize(width: width, height: bar.height)
    }

    /// The idle pill widens to spell out model download, loading and failure states.
    static func idleIsWide(_ status: ModelStatus) -> Bool {
        switch status {
        case .downloading, .loading, .error: true
        case .ready, .standby: false
        }
    }

    static func completedSize(_ completion: PillCompletion) -> CGSize {
        switch completion {
        case .failed: CGSize(width: 360, height: 58)
        case .pasted(undoable: true): CGSize(width: 252, height: bar.height)
        case .pasted, .copied, .practice: CGSize(width: 268, height: bar.height)
        }
    }

    /// Converts a pill center to a position relative to the screen's visible frame (0...1 on each axis).
    static func fraction(of center: CGPoint, in visible: CGRect) -> CGPoint {
        guard visible.width > 0, visible.height > 0 else { return CGPoint(x: 0.5, y: 0) }
        return CGPoint(
            x: min(1, max(0, (center.x - visible.minX) / visible.width)),
            y: min(1, max(0, (center.y - visible.minY) / visible.height))
        )
    }

    static func center(fromFraction fraction: CGPoint, in visible: CGRect) -> CGPoint {
        CGPoint(
            x: visible.minX + min(1, max(0, fraction.x)) * visible.width,
            y: visible.minY + min(1, max(0, fraction.y)) * visible.height
        )
    }

    static func snappedCenter(frame: CGRect, visible: CGRect) -> CGPoint {
        var center = CGPoint(x: frame.midX, y: frame.midY)
        if abs(frame.minX - visible.minX) <= 24 { center.x = visible.minX }
        if abs(frame.maxX - visible.maxX) <= 24 { center.x = visible.maxX - 1 }
        if abs(frame.minY - visible.minY) <= 24 { center.y = visible.minY }
        if abs(frame.maxY - visible.maxY) <= 24 { center.y = visible.maxY - 1 }
        return center
    }

    static func frame(
        size: CGSize,
        in visible: CGRect,
        center: CGPoint?,
        avoiding avoidRect: CGRect? = nil
    ) -> CGRect {
        let area = visible.insetBy(dx: 8, dy: 8)
        let preferred = center ?? CGPoint(x: visible.midX, y: visible.minY + 24 + size.height / 2)
        let x = max(area.minX, min(preferred.x - size.width / 2, area.maxX - size.width))
        let y = max(area.minY, min(preferred.y - size.height / 2, area.maxY - size.height))
        let base = CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)

        guard let avoidRect, !avoidRect.isNull, avoidRect.width > 0, avoidRect.height > 0 else {
            return base
        }
        let padded = avoidRect.insetBy(dx: -8, dy: -10)
        guard base.intersects(padded) else { return base }

        let gap: CGFloat = 14
        let above = CGRect(x: base.minX, y: (avoidRect.maxY + gap).rounded(), width: size.width, height: size.height)
        if above.maxY <= area.maxY && !above.intersects(padded) {
            return above
        }

        let below = CGRect(x: base.minX, y: (avoidRect.minY - size.height - gap).rounded(), width: size.width, height: size.height)
        if below.minY >= area.minY && !below.intersects(padded) {
            return below
        }

        let candidates: [CGRect] = [
            CGRect(x: base.minX, y: (area.maxY - size.height).rounded(), width: size.width, height: size.height),
            CGRect(x: (avoidRect.maxX + gap).rounded(), y: base.minY, width: size.width, height: size.height),
            CGRect(x: (avoidRect.minX - size.width - gap).rounded(), y: base.minY, width: size.width, height: size.height),
            CGRect(x: base.minX, y: area.minY.rounded(), width: size.width, height: size.height)
        ]
        for candidate in candidates {
            if area.contains(candidate) && !candidate.intersects(padded) {
                return candidate
            }
        }

        let fallbackY = base.midY < visible.midY ? (area.maxY - size.height) : area.minY
        let fallbackX = max(area.minX, area.maxX - size.width)
        return CGRect(x: fallbackX.rounded(), y: fallbackY.rounded(), width: size.width, height: size.height)
    }

    static func anchoredFrame(size: CGSize, to anchor: CGRect, in visible: CGRect) -> CGRect {
        let area = visible.insetBy(dx: 8, dy: 8)
        let x = max(area.minX, min(anchor.midX - size.width / 2, area.maxX - size.width))
        let rawY: CGFloat
        if size.height <= anchor.height + 1 {
            rawY = anchor.midY - size.height / 2
        } else if anchor.midY >= visible.midY {
            rawY = anchor.maxY - size.height
        } else {
            rawY = anchor.minY
        }
        let y = max(area.minY, min(rawY, area.maxY - size.height))
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    static func isVisible(state: DictationState, autoHide: Bool) -> Bool {
        state != .idle || !autoHide
    }

    static func shouldShowLiveTranscriptDrawer(
        state: DictationState?,
        manualExpand: Bool?,
        promptRecording: Bool,
        showEnhanceStreamInPill: Bool
    ) -> Bool {
        guard state == .listening else { return false }
        if let manualExpand { return manualExpand }
        return promptRecording && showEnhanceStreamInPill
    }
}

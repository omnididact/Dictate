import SwiftUI

enum DictateTheme {
    static let text = Font.system(size: 12, weight: .medium)
    static let iconSize: CGFloat = 14

    static let prompt = Color(red: 0.78, green: 0.68, blue: 1)
    static let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    static let recording = Color.red
    static let success = Color.green
    static let attention = Color.orange
    static let failure = Color.red
    static let processing = Color(red: 0.38, green: 0.74, blue: 1)

    static let surface = Color.black
}

struct DictateIcon: View {
    let name: String

    init(_ name: String) {
        self.name = name
    }

    var body: some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .symbolRenderingMode(.monochrome)
            .fontWeight(.medium)
            .frame(width: DictateTheme.iconSize, height: DictateTheme.iconSize)
    }
}

struct BlackGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            DictateTheme.shape.fill(.black)
                .overlay { DictateTheme.shape.strokeBorder(.white.opacity(0.36), lineWidth: 1) }
        } else {
            material
                .overlay {
                    DictateTheme.shape.fill(LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.22), location: 0.0),
                            .init(color: .white.opacity(0.06), location: 0.28),
                            .init(color: .clear, location: 0.54),
                            .init(color: .white.opacity(0.035), location: 1.0)
                        ],
                        startPoint: .top, endPoint: .bottom
                    ))
                }
                .overlay {
                    DictateTheme.shape
                        .inset(by: 1)
                        .strokeBorder(
                            LinearGradient(
                                stops: [
                                    .init(color: .white.opacity(0.28), location: 0.0),
                                    .init(color: .clear, location: 0.35),
                                    .init(color: .white.opacity(0.06), location: 1.0)
                                ],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 0.5
                        )
                }
                .overlay {
                    DictateTheme.shape.strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: .white.opacity(0.68), location: 0.0),
                                .init(color: .white.opacity(0.22), location: 0.28),
                                .init(color: .white.opacity(0.10), location: 0.62),
                                .init(color: .white.opacity(0.32), location: 1.0)
                            ],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.95
                    )
                }
        }
    }

    @ViewBuilder private var material: some View {
        if #available(macOS 26.0, *) {
            DictateTheme.shape.fill(.black.opacity(0.86))
                .glassEffect(.regular.tint(.black.opacity(0.72)), in: DictateTheme.shape)
        } else {
            DictateTheme.shape.fill(.ultraThinMaterial)
                .overlay { DictateTheme.shape.fill(.black.opacity(0.88)) }
        }
    }
}

struct DictateLabel: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 5) {
            DictateIcon(systemImage).accessibilityHidden(true)
            Text(title)
        }
    }
}

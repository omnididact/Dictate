import SwiftUI

struct ReleaseNotes: Identifiable {
    let id: String
    var lines: [String] = []

    static let bundled: [ReleaseNotes] = {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(markdown)
    }()

    static func parse(_ markdown: String) -> [ReleaseNotes] {
        var releases: [ReleaseNotes] = []
        for line in markdown.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("## ") {
                releases.append(ReleaseNotes(id: String(line.dropFirst(3))))
            } else if !releases.isEmpty {
                releases[releases.count - 1].lines.append(String(line))
            }
        }
        return releases.filter { !$0.lines.isEmpty }
    }
}

extension SettingsWindowView {
    var versionHistoryPane: some View {
        let info = Bundle.main.infoDictionary
        let releases = ReleaseNotes.bundled
        return VStack(alignment: .leading, spacing: 14) {
            paneHeader("Version history")
            if let version = info?["CFBundleShortVersionString"] as? String,
               let build = info?["CFBundleVersion"] as? String {
                Text("Installed: Dictate \(version) (build \(build))")
                    .foregroundStyle(.secondary)
            }
            if releases.isEmpty {
                Text("Release notes are unavailable in this build.")
            }
            ForEach(releases) { release in
                ReleaseCard(release: release, expanded: release.id == releases.first?.id)
            }
        }
    }
}

private struct ReleaseCard: View {
    let release: ReleaseNotes
    @State var expanded: Bool

    var body: some View {
        SettingsGroup {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(release.lines.indices, id: \.self) { index in
                        let line = release.lines[index]
                        if line.hasPrefix("### ") {
                            Text(String(line.dropFirst(4)))
                                .fontWeight(.semibold)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.top, 5)
                        } else if line.hasPrefix("- ") {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text("•").accessibilityHidden(true)
                                Text(String(line.dropFirst(2)))
                            }
                        } else {
                            Text(line)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, 6)
            } label: {
                Text(release.id).font(.headline)
            }
            .font(.system(size: 12.5))
            .padding(13)
        }
    }
}

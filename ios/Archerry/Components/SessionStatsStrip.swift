import ArrowEngine
import SwiftUI

/// How a session's arrows grouped: the group size, which way the group
/// sits, and the misses. Side by side when they fit at the reader's text
/// size, one under another when they don't; never shrunk to fit.
struct SessionStatsStrip: View {
    let group: SessionGroup

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                ForEach(items, id: \.label) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.value)
                            .font(.headline)
                        Text(item.label)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(spacing: 6) {
                ForEach(items, id: \.label) { item in
                    LabeledContent(item.label, value: item.value)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(group))
    }

    private var items: [(label: String, value: String)] {
        [
            ("Group, \(Format.hits(group.hits.count))", group.groupSize.map { Format.distance($0) } ?? "None"),
            ("Group sits", Self.position(group)),
            ("Misses", "\(group.misses) of \(group.arrows.count)"),
        ]
    }

    /// Where the group sits on the face in two words: "Low right".
    static func position(_ group: SessionGroup) -> String {
        guard group.center != nil else { return "No hits" }
        let words = [group.vertical.map { $0 == .up ? "high" : "low" },
                     group.horizontal.map { $0 == .right ? "right" : "left" }].compactMap { $0 }
        guard let first = words.first else { return "Centred" }
        return ([first.capitalized] + words.dropFirst()).joined(separator: " ")
    }

    static func spoken(_ group: SessionGroup) -> String {
        let size = group.groupSize.map { "group \(Format.distance($0))" } ?? "no group"
        let sight = group.center == nil ? "" : ", \(Format.groupOffset(group))"
        return "\(size)\(sight), \(group.misses) of \(group.arrows.count) missed"
    }
}

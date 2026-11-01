import ArrowEngine
import SwiftUI

/// How a session's arrows grouped: the group size, which way to move the
/// sight, and the misses. Shown on a session's card and while the target
/// is being marked.
struct SessionStatsStrip: View {
    let group: SessionGroup

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            column(
                label: "Group",
                value: group.groupSize.map { Format.distance($0) } ?? "—",
                caption: "\(group.hits.count) \(group.hits.count == 1 ? "hit" : "hits")"
            )
            column(label: "Sight", value: Format.sightMove(group), caption: Format.groupOffset(group))
            column(label: "Misses", value: "\(group.misses)", caption: "of \(group.arrows.count)")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(group))
    }

    private func column(label: String, value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.statLabel)
                .foregroundStyle(Palette.textSecondary)
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.textPrimary)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(caption)
                .font(.system(size: 12))
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func spoken(_ group: SessionGroup) -> String {
        let size = group.groupSize.map { "group \(Format.distance($0))" } ?? "no group"
        let sight = group.center == nil ? "" : ", sight \(Format.sightMove(group)), \(Format.groupOffset(group))"
        return "\(size)\(sight), \(group.misses) of \(group.arrows.count) missed"
    }
}

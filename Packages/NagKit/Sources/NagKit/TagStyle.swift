import NagCore
import SwiftUI

extension TagColor {
    public var color: Color {
        switch self {
        case .red: .red
        case .pink: .pink
        case .purple: .purple
        case .yellow: .yellow
        case .brown: .brown
        case .teal: .teal
        case .gray: .gray
        }
    }
}

/// A list's tag as a small colored capsule.
public struct TagPill: View {
    let tag: ListTag

    public init(_ tag: ListTag) {
        self.tag = tag
    }

    public var body: some View {
        Text(tag.name)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, Space.s)
            .padding(.vertical, Space.xxs)
            .foregroundStyle(tag.color.color)
            .background(tag.color.color.opacity(0.15), in: Capsule())
    }
}

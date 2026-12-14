import SwiftUI

/// 说话人标签：有名字的上色，没名字的灰色虚线框，「未知」只有灰底。弹窗、文稿、说话人面板用同一个。
struct SpeakerChip: View {
    let name: String?
    let label: String

    var body: some View {
        let color = SpeakerPalette.color(for: name)
        Text(SpeakerName.display(name: name, label: label))
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .foregroundStyle(color ?? .secondary)
            .background(Capsule().fill((color ?? .gray).opacity(color == nil ? 0.10 : 0.16)))
            .overlay {
                if color == nil && label != "?" {
                    Capsule().strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            }
    }
}

/// 说话人的小圆点：有名字上色，没名字虚线圈。
struct SpeakerDot: View {
    let name: String?
    var size: CGFloat = 10

    var body: some View {
        if let color = SpeakerPalette.color(for: name) {
            Circle().fill(color).frame(width: size, height: size)
        } else {
            Circle().strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.2, dash: [2, 2])).frame(width: size, height: size)
        }
    }
}

struct EmptyHint: View {
    let icon: String
    let text: String
    var detail: String?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
            Text(text).font(.title3).foregroundStyle(.secondary)
            if let detail { Text(detail).font(.callout).foregroundStyle(.tertiary).multilineTextAlignment(.center) }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

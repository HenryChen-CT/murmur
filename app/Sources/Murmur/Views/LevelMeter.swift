import SwiftUI

/// 录音时的实时波形：最近 40 个电平，胶囊竖条，从左往右滚动。
struct LevelMeter: View {
    let levels: [Double]
    var count = Recorder.levelCount

    var body: some View {
        let padded = Array(repeating: 0.0, count: max(0, count - levels.count)) + levels.suffix(count)
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(padded.enumerated()), id: \.offset) { _, v in
                Capsule()
                    .fill(Color.red.opacity(0.35 + 0.65 * v))
                    .frame(width: 3, height: 3 + 25 * v)
            }
        }
        .frame(height: 30)
        .animation(.easeOut(duration: 0.1), value: levels)
    }
}

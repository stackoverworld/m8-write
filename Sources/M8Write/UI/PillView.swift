import SwiftUI

struct PillView: View {
    static let height: CGFloat = 36
    var model: PillModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.isPresented {
                HStack(spacing: 9) {
                    icon.frame(width: 18, height: 18)
                    label.font(.system(size: 13, weight: .medium)).lineLimit(isFailure ? 2 : 1)
                    if isWorking {
                        Button("Stop", systemImage: "xmark", action: model.cancel)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .help("Stop (Esc)")
                    }
                    if case .held(_, let text) = model.state {
                        Button("Copy Result") { model.copy(text) }.controlSize(.small).fixedSize()
                    }
                }
                .padding(.horizontal, 15)
                .frame(minHeight: Self.height)
                .fixedSize(horizontal: false, vertical: true)
                .glassEffect(.regular, in: .rect(cornerRadius: Self.height / 2, style: .continuous))
                .overlay { if isWorking { EdgeLight(cornerRadius: Self.height / 2).transition(.opacity) } }
                .transition(reduceMotion ? .opacity : .scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 24)
        .frame(width: 460, height: 120)
    }

    private var isWorking: Bool { if case .working = model.state { true } else { false } }

    private var isSuccess: Bool { if case .success = model.state { true } else { false } }

    private var isFailure: Bool {
        switch model.state {
        case .failure, .held: true
        case .working, .success: false
        }
    }

    @ViewBuilder private var icon: some View {
        switch model.state {
        // One view for both, so the wave itself turns into the check mark.
        case .working, .success:
            StatusMark(isDone: isSuccess)
        case .failure, .held:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var label: some View {
        switch model.state {
        case .working(let text), .success(let text), .failure(let text), .held(let text, _): Text(text)
        }
    }
}

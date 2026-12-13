import SwiftUI
import UIKit

/// Bulletproof multi-touch hold button backed by UIView so simultaneous Steer + Gas/Brake touches
/// NEVER cancel each other on iOS!
struct MultiTouchHoldPad<Content: View>: View {
    let onChanged: (Bool) -> Void
    @ViewBuilder let content: (Bool) -> Content
    @State private var isPressed: Bool = false

    var body: some View {
        ZStack {
            content(isPressed)
            HoldTouchOverlay { pressed in
                if isPressed != pressed {
                    isPressed = pressed
                    onChanged(pressed)
                }
            }
        }
    }
}

private struct HoldTouchOverlay: UIViewRepresentable {
    let onChanged: (Bool) -> Void

    func makeUIView(context: Context) -> HoldTouchUIView {
        let view = HoldTouchUIView()
        view.onChanged = onChanged
        return view
    }

    func updateUIView(_ uiView: HoldTouchUIView, context: Context) {
        uiView.onChanged = onChanged
    }
}

private final class HoldTouchUIView: UIView {
    var onChanged: ((Bool) -> Void)?
    private var activeTouches = Set<UITouch>()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.formUnion(touches)
        onChanged?(true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        if activeTouches.isEmpty {
            onChanged?(false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        if activeTouches.isEmpty {
            onChanged?(false)
        }
    }
}

/// Unified Left/Right steering pad backed by ONE single UIView so sliding your thumb from Left to Right
/// switches steering direction seamlessly without lifting!
struct UnifiedSteerButtonsPad: View {
    let onSteerChanged: (Float) -> Void
    @State private var steerDir: Float = 0.0

    var body: some View {
        ZStack {
            HStack(spacing: 12) {
                padVisual(systemName: "chevron.left", pressed: steerDir < -0.5)
                padVisual(systemName: "chevron.right", pressed: steerDir > 0.5)
            }

            UnifiedSteerOverlay { dir in
                if steerDir != dir {
                    steerDir = dir
                    onSteerChanged(dir)
                }
            }
        }
    }

    private func padVisual(systemName: String, pressed: Bool) -> some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(pressed ? Color.white.opacity(0.32) : Color.black.opacity(0.34))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(pressed ? Color.white.opacity(0.88) : Color.white.opacity(0.22), lineWidth: pressed ? 2.2 : 1.2)
            )
            .overlay(
                Image(systemName: systemName)
                    .font(.system(size: 28, weight: .black))
                    .foregroundColor(.white.opacity(pressed ? 1.0 : 0.78))
            )
            .scaleEffect(pressed ? 0.95 : 1.0)
    }
}

private struct UnifiedSteerOverlay: UIViewRepresentable {
    let onChange: (Float) -> Void

    func makeUIView(context: Context) -> UnifiedSteerUIView {
        let view = UnifiedSteerUIView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: UnifiedSteerUIView, context: Context) {
        uiView.onChange = onChange
    }
}

private final class UnifiedSteerUIView: UIView {
    var onChange: ((Float) -> Void)?
    private var activeTouches = Set<UITouch>()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func recompute() {
        guard !activeTouches.isEmpty else {
            onChange?(0.0)
            return
        }
        var leftActive = false
        var rightActive = false
        let mid = bounds.midX
        for t in activeTouches {
            let x = t.location(in: self).x
            if x < mid { leftActive = true } else { rightActive = true }
        }
        if leftActive && rightActive {
            onChange?(0.0)
        } else if leftActive {
            onChange?(-1.0)
        } else if rightActive {
            onChange?(1.0)
        } else {
            onChange?(0.0)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.formUnion(touches)
        recompute()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        recompute()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        recompute()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        recompute()
    }
}

/// Relative analog thumb-drag steering pad (touch-down = neutral 0.0, 6% deadzone, full lock at ~70pt drag!).
struct MultiTouchDragSteerPad: View {
    let onSteerChanged: (Float) -> Void
    @State private var normalizedX: Float = 0.0
    @State private var isDragging: Bool = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.black.opacity(isDragging ? 0.45 : 0.28))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color.white.opacity(isDragging ? 0.48 : 0.20), lineWidth: 1.5)
                    )

                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(height: 6)
                    .padding(.horizontal, 26)

                Rectangle()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: 2, height: 18)

                HStack {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white.opacity(normalizedX < -0.08 ? 0.95 : 0.35))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white.opacity(normalizedX > 0.08 ? 0.95 : 0.35))
                }
                .padding(.horizontal, 18)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 1.0, green: 0.42, blue: 0.22), Color(red: 0.95, green: 0.18, blue: 0.35)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 48, height: 48)
                    .shadow(color: Color(red: 1.0, green: 0.3, blue: 0.2).opacity(0.55), radius: 10)
                    .offset(x: CGFloat(normalizedX) * (geo.size.width * 0.36))

                DragSteerOverlay { val, active in
                    normalizedX = val
                    isDragging = active
                    onSteerChanged(val)
                }
            }
        }
    }
}

private struct DragSteerOverlay: UIViewRepresentable {
    let onChange: (Float, Bool) -> Void

    func makeUIView(context: Context) -> DragSteerUIView {
        let view = DragSteerUIView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: DragSteerUIView, context: Context) {
        uiView.onChange = onChange
    }
}

private final class DragSteerUIView: UIView {
    var onChange: ((Float, Bool) -> Void)?
    private var trackedTouch: UITouch?
    private var originX: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard trackedTouch == nil, let t = touches.first else { return }
        trackedTouch = t
        // Relative steering: touch-down starts cleanly at neutral 0.0 (zero sudden jerk!)
        originX = t.location(in: self).x
        onChange?(0.0, true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = trackedTouch, touches.contains(t) else { return }
        let dx = t.location(in: self).x - originX
        let raw = Float(dx / 72.0) // Full lock at ~72 pt thumb travel
        let dead: Float = 0.06
        if abs(raw) < dead {
            onChange?(0.0, true)
        } else {
            let scaled = (abs(raw) - dead) / (1.0 - dead)
            let clamped = min(max(scaled, 0.0), 1.0) * (raw >= 0 ? 1.0 : -1.0)
            onChange?(clamped, true)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = trackedTouch, touches.contains(t) else { return }
        trackedTouch = nil
        onChange?(0.0, false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = trackedTouch, touches.contains(t) else { return }
        trackedTouch = nil
        onChange?(0.0, false)
    }
}

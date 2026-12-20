import SwiftUI

enum AssistPanel: Equatable {
    case none
    case keyboard
    case wheel
}

struct AssistKeySpec: Identifiable {
    let label: String
    let code: Int
    let minWidth: CGFloat
    var id: Int { code }

    init(_ label: String, _ code: Int, minWidth: CGFloat = 40) {
        self.label = label
        self.code = code
        self.minWidth = minWidth
    }
}

/// Small floating dock. Only its two buttons capture touches.
struct AssistDock: View {
    @Binding var active: AssistPanel
    let controller: WebController
    var showsKeyboard: Bool = true
    var showsWheel: Bool = true

    var body: some View {
        HStack(spacing: 10) {
            if showsKeyboard {
                AssistDockButton(systemImage: "keyboard",
                                 active: active == .keyboard,
                                 label: "辅助键盘") {
                    active = active == .keyboard ? .none : .keyboard
                }
            }
            if showsWheel {
                AssistDockButton(systemImage: "gamecontroller.fill",
                                 active: active == .wheel,
                                 label: "游戏轮盘") {
                    active = active == .wheel ? .none : .wheel
                }
            }
        }
    }
}

private struct AssistDockButton: View {
    let systemImage: String
    let active: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 46, height: 46)
                .background(
                    Circle().fill(active ? Color.accentColor.opacity(0.92) : Color.black.opacity(0.55))
                )
                .overlay(
                    Circle().stroke(Color.white.opacity(active ? 0.45 : 0.22), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Holdable key button: sends keydown on touch-down and keyup on touch-up.
struct AssistKeyButton: View {
    let label: String
    let code: Int
    let controller: WebController
    var minWidth: CGFloat = 40
    var height: CGFloat = 30
    var fontSize: CGFloat = 13

    @State private var pressed = false

    var body: some View {
        Text(label)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .padding(.horizontal, 9)
            .frame(minWidth: minWidth, minHeight: height)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.white.opacity(pressed ? 0.34 : 0.13))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { _ in
                        pressed = true
                        // JS dedupes repeated keydown; calling on every move means a
                        // stuck visual state after an interrupted touch still recovers.
                        controller.keyDown(code)
                    }
                    .onEnded { _ in
                        pressed = false
                        controller.keyUp(code)
                    }
            )
            .onDisappear {
                if pressed {
                    pressed = false
                    controller.keyUp(code)
                }
            }
    }
}

struct KeyboardPanel: View {
    let controller: WebController
    let onClose: () -> Void

    private static let rows: [[AssistKeySpec]] = [
        [
            AssistKeySpec("Esc", 27, minWidth: 42),
            AssistKeySpec("Tab", 9, minWidth: 42),
            AssistKeySpec("Shift", 16, minWidth: 48),
            AssistKeySpec("Ctrl", 17, minWidth: 44),
            AssistKeySpec("Alt", 18, minWidth: 38),
            AssistKeySpec("空格", 32, minWidth: 50),
            AssistKeySpec("回车", 13, minWidth: 48),
            AssistKeySpec("⌫", 8, minWidth: 38)
        ],
        [
            AssistKeySpec("F1", 112), AssistKeySpec("F2", 113), AssistKeySpec("F3", 114),
            AssistKeySpec("F4", 115), AssistKeySpec("F5", 116), AssistKeySpec("F6", 117),
            AssistKeySpec("F7", 118), AssistKeySpec("F8", 119)
        ],
        [
            AssistKeySpec("F9", 120), AssistKeySpec("F10", 121), AssistKeySpec("F11", 122),
            AssistKeySpec("F12", 123), AssistKeySpec("PgUp", 33, minWidth: 46),
            AssistKeySpec("PgDn", 34, minWidth: 46), AssistKeySpec("Home", 36, minWidth: 46),
            AssistKeySpec("End", 35, minWidth: 42)
        ],
        [
            AssistKeySpec("←", 37), AssistKeySpec("↑", 38), AssistKeySpec("↓", 40),
            AssistKeySpec("→", 39), AssistKeySpec("Z", 90, minWidth: 34),
            AssistKeySpec("X", 88, minWidth: 34), AssistKeySpec("Q", 81, minWidth: 34),
            AssistKeySpec("W", 87, minWidth: 34)
        ]
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("辅助键盘")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
                Spacer(minLength: 8)
                Button("收起", action: onClose)
                    .font(.caption)
                    .foregroundColor(.white)
                    .buttonStyle(.plain)
            }

            ForEach(Self.rows.indices, id: \.self) { rowIndex in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Self.rows[rowIndex]) { key in
                            AssistKeyButton(label: key.label,
                                            code: key.code,
                                            controller: controller,
                                            minWidth: key.minWidth)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.78))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }
}

struct WheelPanel: View {
    let controller: WebController
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("游戏轮盘")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
                Spacer(minLength: 8)
                Button("收起", action: onClose)
                    .font(.caption)
                    .foregroundColor(.white)
                    .buttonStyle(.plain)
            }

            GameWheelPad(controller: controller)
                .frame(width: 150, height: 150)

            HStack(spacing: 6) {
                AssistKeyButton(label: "Esc", code: 27, controller: controller, minWidth: 40, height: 28, fontSize: 12)
                AssistKeyButton(label: "Shift", code: 16, controller: controller, minWidth: 44, height: 28, fontSize: 12)
                AssistKeyButton(label: "Tab", code: 9, controller: controller, minWidth: 40, height: 28, fontSize: 12)
                AssistKeyButton(label: "回车", code: 13, controller: controller, minWidth: 42, height: 28, fontSize: 12)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 222)
        .background(
            RoundedRectangle(cornerRadius: 20).fill(Color.black.opacity(0.78))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }
}

private struct GameWheelPad: View {
    let controller: WebController

    @State private var held: Set<Int> = []
    @State private var gestureActive = false
    @State private var startedInCenter = false
    @State private var centerCandidate = false

    private let centerRadius: CGFloat = 25

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Circle().fill(Color.black.opacity(0.42))
                Circle().stroke(Color.white.opacity(0.28), lineWidth: 1)
                Circle()
                    .stroke(Color.white.opacity(0.08), lineWidth: 18)
                    .padding(20)

                VStack {
                    Image(systemName: "arrowtriangle.up.fill")
                    Spacer()
                    Image(systemName: "arrowtriangle.down.fill")
                }
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white.opacity(0.68))
                .padding(.vertical, 9)

                HStack {
                    Image(systemName: "arrowtriangle.left.fill")
                    Spacer()
                    Image(systemName: "arrowtriangle.right.fill")
                }
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white.opacity(0.68))
                .padding(.horizontal, 9)

                Circle()
                    .fill(Color.white.opacity(centerCandidate ? 0.36 : 0.16))
                    .frame(width: 46, height: 46)
                    .overlay(
                        Text("OK")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                    )
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        update(location: value.location, size: geometry.size)
                    }
                    .onEnded { _ in finish() }
            )
        }
        .frame(width: 150, height: 150)
        .onDisappear { releaseHeld() }
        .accessibilityLabel("游戏轮盘，拖动选择方向，中心确认")
    }

    private func update(location: CGPoint, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let dx = location.x - center.x
        let dy = location.y - center.y
        let distance = sqrt(dx * dx + dy * dy)

        if !gestureActive {
            gestureActive = true
            startedInCenter = distance < centerRadius
            centerCandidate = startedInCenter
        }

        if startedInCenter {
            centerCandidate = distance < centerRadius
            setHeld([])
            return
        }

        if distance < centerRadius {
            setHeld([])
            return
        }

        var desired = Set<Int>()
        let ax = abs(dx)
        let ay = abs(dy)
        if ax > ay * 0.45 {
            desired.insert(dx < 0 ? 37 : 39)
        }
        if ay > ax * 0.45 {
            desired.insert(dy < 0 ? 38 : 40)
        }
        setHeld(desired)
    }

    private func finish() {
        if centerCandidate && held.isEmpty {
            controller.tap(13)
        }
        releaseHeld()
        gestureActive = false
        startedInCenter = false
        centerCandidate = false
    }

    private func setHeld(_ desired: Set<Int>) {
        let old = held
        for code in old.subtracting(desired) {
            controller.keyUp(code)
        }
        for code in desired.subtracting(old) {
            controller.keyDown(code)
        }
        held = desired
    }

    private func releaseHeld() {
        for code in held {
            controller.keyUp(code)
        }
        held.removeAll()
    }
}

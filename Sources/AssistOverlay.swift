import SwiftUI

struct AssistKeyOption: Identifiable {
    let code: Int
    let label: String
    var id: Int { code }
}

enum AssistKeyCatalog {
    static let defaultKeys: [Int] = [13, 113, 119, 27, 90, 88, 17, 16, 81, 82]

    /// Default positions mirror the JoiPlay-style reference layout: two pill keys
    /// on each upper side, circular keys in two columns on the right, D-pad left.
    static let defaultPositions: [CGPoint] = [
        CGPoint(x: 0.075, y: 0.36), CGPoint(x: 0.165, y: 0.36),
        CGPoint(x: 0.825, y: 0.35), CGPoint(x: 0.915, y: 0.36),
        CGPoint(x: 0.83, y: 0.52), CGPoint(x: 0.92, y: 0.52),
        CGPoint(x: 0.82, y: 0.65), CGPoint(x: 0.92, y: 0.65),
        CGPoint(x: 0.83, y: 0.78), CGPoint(x: 0.92, y: 0.78)
    ]

    /// Portrait screens are narrower; spread the keys so they do not overlap.
    static let portraitPositions: [CGPoint] = [
        CGPoint(x: 0.18, y: 0.30), CGPoint(x: 0.45, y: 0.30),
        CGPoint(x: 0.67, y: 0.30), CGPoint(x: 0.89, y: 0.31),
        CGPoint(x: 0.75, y: 0.52), CGPoint(x: 0.92, y: 0.52),
        CGPoint(x: 0.75, y: 0.66), CGPoint(x: 0.92, y: 0.66),
        CGPoint(x: 0.75, y: 0.80), CGPoint(x: 0.92, y: 0.80)
    ]

    static let options: [AssistKeyOption] = {
        var result: [AssistKeyOption] = []
        var seen = Set<Int>()

        func add(_ code: Int, _ label: String) {
            if seen.insert(code).inserted {
                result.append(AssistKeyOption(code: code, label: label))
            }
        }

        add(13, "ENTER")
        add(27, "ESCAPE")
        add(16, "SHIFT_LEFT")
        add(17, "CTRL_LEFT")
        add(18, "ALT_LEFT")
        add(32, "SPACE")
        add(9, "TAB")
        add(8, "BACKSPACE")
        add(20, "CAPS_LOCK")
        for f in 1...12 {
            add(111 + f, "F\(f)")
        }
        add(37, "ARROW_LEFT")
        add(38, "ARROW_UP")
        add(39, "ARROW_RIGHT")
        add(40, "ARROW_DOWN")
        add(33, "PAGE_UP")
        add(34, "PAGE_DOWN")
        add(36, "HOME")
        add(35, "END")
        add(45, "INSERT")
        add(46, "DELETE")
        for c in 65...90 {
            add(c, String(UnicodeScalar(UInt8(c))))
        }
        for d in 48...57 {
            add(d, String(UnicodeScalar(UInt8(d))))
        }
        add(187, "=")
        add(189, "-")
        add(219, "[")
        add(221, "]")
        add(220, "\\")
        add(59, ";")
        add(222, "'")
        add(188, ",")
        add(190, ".")
        add(191, "/")
        add(192, "`")
        return result
    }()

    static func label(for code: Int) -> String {
        options.first(where: { $0.code == code })?.label ?? String(code)
    }
}

/// The JoiPlay-style virtual gamepad overlay: no permanent bottom dock, no popup
/// panels. The D-pad sits bottom-left, the extra keyboard keys sit around the
/// upper edges and right side, all semi-transparent over the game.
struct VirtualGamepadOverlay: View {
    let controller: any AssistInputSink
    let game: Game

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let scale = game.assistKeyScale
            let opacity = game.assistOpacityValue
            let keys = game.assistKeyCodeValues
            let isPortrait = width < height
            let positions = isPortrait ? AssistKeyCatalog.portraitPositions : AssistKeyCatalog.defaultPositions
            let dpadPoint = isPortrait ? CGPoint(x: 0.20, y: 0.64) : CGPoint(x: 0.155, y: 0.62)

            ZStack {
                if game.wantsAssistDPad {
                    JoiDPad(controller: controller, opacity: opacity)
                        .frame(width: 138 * scale, height: 138 * scale)
                        .position(x: width * dpadPoint.x, y: height * dpadPoint.y)
                }

                if game.wantsAssistExtraKeys {
                    ForEach(0..<10, id: \.self) { index in
                        let point = positions[index]
                        JoiPadKey(label: AssistKeyCatalog.label(for: keys[index]),
                                  code: keys[index],
                                  controller: controller,
                                  circular: index >= 4,
                                  opacity: opacity,
                                  scale: scale)
                            .position(x: width * point.x, y: height * point.y)
                    }
                }
            }
            .frame(width: width, height: height)
        }
    }
}

/// A single semi-transparent gamepad key (pill or circle), held for key repeat-free
/// movement/menu use: keydown while pressed, keyup on release.
struct JoiPadKey: View {
    let label: String
    let code: Int
    let controller: any AssistInputSink
    let circular: Bool
    let opacity: Double
    let scale: CGFloat

    @State private var pressed = false

    var body: some View {
        let diameter = 49 * scale
        let pillWidth = 64 * scale
        let pillHeight = 30 * scale
        let fontSize: CGFloat = label.count > 5 ? 8.5 : (label.count > 3 ? 9.5 : 13)
        let fill = pressed
            ? Color.white.opacity(0.30)
            : Color.black.opacity(max(0.25, min(0.95, opacity)))

        Text(label)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .foregroundColor(.white.opacity(0.95))
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .frame(width: circular ? diameter : pillWidth,
                   height: circular ? diameter : pillHeight)
            .background(
                Group {
                    if circular {
                        Circle().fill(fill)
                    } else {
                        RoundedRectangle(cornerRadius: 6 * scale).fill(fill)
                    }
                }
            )
            .overlay(
                Group {
                    if circular {
                        Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                    } else {
                        RoundedRectangle(cornerRadius: 6 * scale).stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                    }
                }
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { _ in
                        pressed = true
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
            .accessibilityLabel(label)
    }
}

/// Cross-shaped D-pad. A single dragging thumb can hold diagonal directions.
struct JoiDPad: View {
    let controller: any AssistInputSink
    let opacity: Double

    @State private var held: Set<Int> = []
    @State private var gestureActive = false
    @State private var startedInCenter = false
    @State private var centerCandidate = false

    private let arrowCodes = (up: 38, down: 40, left: 37, right: 39)
    private let okCode = 13

    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            let cell = size * 0.30
            let arrowFont = max(11, size * 0.105)
            let fill = Color.black.opacity(max(0.25, min(0.95, opacity)))
            ZStack {
                dpadCell(size: cell, active: held.contains(arrowCodes.up)) {
                    Image(systemName: "arrowtriangle.up.fill").font(.system(size: arrowFont, weight: .bold))
                }
                .position(x: size * 0.5, y: size * 0.19)

                dpadCell(size: cell, active: held.contains(arrowCodes.left)) {
                    Image(systemName: "arrowtriangle.left.fill").font(.system(size: arrowFont, weight: .bold))
                }
                .position(x: size * 0.19, y: size * 0.5)

                dpadCell(size: cell, active: held.contains(arrowCodes.right)) {
                    Image(systemName: "arrowtriangle.right.fill").font(.system(size: arrowFont, weight: .bold))
                }
                .position(x: size * 0.81, y: size * 0.5)

                dpadCell(size: cell, active: held.contains(arrowCodes.down)) {
                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: arrowFont, weight: .bold))
                }
                .position(x: size * 0.5, y: size * 0.81)

                Circle()
                    .fill(centerCandidate ? Color.white.opacity(0.34) : fill)
                    .frame(width: size * 0.20, height: size * 0.20)
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.6))
                    .overlay(Circle().fill(Color.white.opacity(0.35)).frame(width: size * 0.045, height: size * 0.045))
                    .position(x: size * 0.5, y: size * 0.5)
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        update(location: value.location, size: size)
                    }
                    .onEnded { _ in finish() }
            )
        }
        .onDisappear { releaseHeld() }
        .accessibilityLabel("方向键，中心为确认")
    }

    private func dpadCell<Content: View>(size: CGFloat, active: Bool, @ViewBuilder content: () -> Content) -> some View {
        let fill = active
            ? Color.white.opacity(0.30)
            : Color.black.opacity(max(0.25, min(0.95, opacity)))
        return content()
            .foregroundColor(.white.opacity(0.90))
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.18).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: size * 0.18).stroke(Color.white.opacity(0.18), lineWidth: 0.6))
    }

    private func update(location: CGPoint, size: CGFloat) {
        let center = size / 2
        let dx = location.x - center
        let dy = location.y - center
        let distance = sqrt(dx * dx + dy * dy)
        let centerRadius = size * 0.16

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
        let threshold = size * 0.10
        if ax > threshold && ax > ay * 0.45 {
            desired.insert(dx < 0 ? arrowCodes.left : arrowCodes.right)
        }
        if ay > threshold && ay > ax * 0.45 {
            desired.insert(dy < 0 ? arrowCodes.up : arrowCodes.down)
        }
        setHeld(desired)
    }

    private func finish() {
        if centerCandidate && held.isEmpty {
            controller.tap(okCode)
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

/// JoiPlay-style in-game menu opened by the small top-edge chevron.
struct AssistGameMenu: View {
    let gamepadVisible: Bool
    let onResume: () -> Void
    let onFullKeyboard: () -> Void
    let onSettings: () -> Void
    let onToggleGamepad: () -> Void
    let onRotate: (() -> Void)?
    let onExit: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            row("返回游戏", "arrow.uturn.backward", action: onResume)
            divider
            row("全键盘", "keyboard", action: onFullKeyboard)
            divider
            row("虚拟手柄设置", "gearshape", action: onSettings)
            divider
            row(gamepadVisible ? "隐藏虚拟手柄" : "显示虚拟手柄", "gamecontroller", action: onToggleGamepad)
            if let onRotate {
                divider
                row("旋转屏幕", "rotate.right", action: onRotate)
            }
            if let onExit {
                divider
                row("退出游戏", "xmark.square", tint: .red, action: onExit)
            }
        }
        .frame(width: 224)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.86)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.16), lineWidth: 0.6))
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.5)
    }

    private func row(_ title: String, _ systemImage: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                Spacer()
            }
            .foregroundColor(tint)
            .padding(.horizontal, 14)
            .frame(height: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

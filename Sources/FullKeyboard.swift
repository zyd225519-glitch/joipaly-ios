import SwiftUI

enum FullKeyAction {
    case normal
    case text
    case backspace
    case enter
}

struct FullKeySpec {
    let label: String
    let code: Int
    let text: String?
    let action: FullKeyAction
    let width: CGFloat

    init(_ label: String, _ code: Int, text: String? = nil,
         action: FullKeyAction = .normal, width: CGFloat = 32) {
        self.label = label
        self.code = code
        self.text = text
        self.action = action
        self.width = width
    }
}

/// Full QWERTY keyboard with function keys, numbers, punctuation and navigation
/// keys. It dispatches synthetic keydown/keyup to the game and inserts text into
/// a focused input/textarea/contenteditable element when present.
struct FullKeyboardPanel: View {
    let controller: any AssistInputSink
    let onClose: () -> Void

    private static let rows: [[FullKeySpec]] = {
        var rows: [[FullKeySpec]] = []

        var functionRow: [FullKeySpec] = [FullKeySpec("ESC", 27, width: 42)]
        for f in 1...12 {
            functionRow.append(FullKeySpec("F\(f)", 111 + f))
        }
        rows.append(functionRow)

        var numberRow: [FullKeySpec] = [FullKeySpec("`", 192, text: "`")]
        let digits = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        for (i, d) in digits.enumerated() {
            numberRow.append(FullKeySpec(d, 49 + i, text: d))
        }
        numberRow.append(FullKeySpec("-", 189, text: "-"))
        numberRow.append(FullKeySpec("=", 187, text: "="))
        numberRow.append(FullKeySpec("⌫", 8, action: .backspace, width: 48))
        rows.append(numberRow)

        var qwertyRow: [FullKeySpec] = [FullKeySpec("TAB", 9, width: 46)]
        for letter in ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"] {
            qwertyRow.append(FullKeySpec(letter, Int(letter.uppercased().unicodeScalars.first!.value), text: letter))
        }
        qwertyRow.append(FullKeySpec("[", 219, text: "["))
        qwertyRow.append(FullKeySpec("]", 221, text: "]"))
        qwertyRow.append(FullKeySpec("\\", 220, text: "\\", width: 40))
        rows.append(qwertyRow)

        var homeRow: [FullKeySpec] = []
        for letter in ["a", "s", "d", "f", "g", "h", "j", "k", "l"] {
            homeRow.append(FullKeySpec(letter, Int(letter.uppercased().unicodeScalars.first!.value), text: letter))
        }
        homeRow.append(FullKeySpec(";", 59, text: ";"))
        homeRow.append(FullKeySpec("'", 222, text: "'"))
        homeRow.append(FullKeySpec("ENTER", 13, action: .enter, width: 64))
        rows.append(homeRow)

        var bottomLetterRow: [FullKeySpec] = [FullKeySpec("SHIFT", 16, width: 62)]
        for letter in ["z", "x", "c", "v", "b", "n", "m"] {
            bottomLetterRow.append(FullKeySpec(letter, Int(letter.uppercased().unicodeScalars.first!.value), text: letter))
        }
        bottomLetterRow.append(FullKeySpec(",", 188, text: ","))
        bottomLetterRow.append(FullKeySpec(".", 190, text: "."))
        bottomLetterRow.append(FullKeySpec("/", 191, text: "/"))
        bottomLetterRow.append(FullKeySpec("SHIFT", 16, width: 62))
        rows.append(bottomLetterRow)

        var controlRow: [FullKeySpec] = [
            FullKeySpec("CTRL", 17, width: 44),
            FullKeySpec("ALT", 18, width: 40),
            FullKeySpec("空格", 32, text: " ", width: 140),
            FullKeySpec("ALT", 18, width: 40),
            FullKeySpec("CTRL", 17, width: 44),
            FullKeySpec("←", 37, width: 36),
            FullKeySpec("↑", 38, width: 36),
            FullKeySpec("↓", 40, width: 36),
            FullKeySpec("→", 39, width: 36),
            FullKeySpec("PGUP", 33, width: 48),
            FullKeySpec("PGDN", 34, width: 48),
            FullKeySpec("HOME", 36, width: 48),
            FullKeySpec("END", 35, width: 44)
        ]
        controlRow.append(FullKeySpec("ESC", 27, width: 42))
        rows.append(controlRow)

        return rows
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("全键盘")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
                Text("Shift 可输入大写/符号")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.5))
                Spacer(minLength: 8)
                Button("收起", action: onClose)
                    .font(.caption)
                    .foregroundColor(.white)
                    .buttonStyle(.plain)
            }

            ForEach(Self.rows.indices, id: \.self) { rowIndex in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(Self.rows[rowIndex].indices, id: \.self) { keyIndex in
                            FullKeyboardKeyView(spec: Self.rows[rowIndex][keyIndex],
                                                controller: controller)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.80)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.16), lineWidth: 0.6))
    }
}

private struct FullKeyboardKeyView: View {
    let spec: FullKeySpec
    let controller: any AssistInputSink

    @State private var pressed = false

    var body: some View {
        Text(spec.label)
            .font(.system(size: labelFontSize, weight: .semibold, design: .rounded))
            .foregroundColor(.white.opacity(0.95))
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .padding(.horizontal, spec.width > 36 ? 7 : 4)
            .frame(minWidth: spec.width, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(pressed ? 0.34 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color.white.opacity(0.18), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { _ in
                        if !pressed {
                            pressed = true
                            controller.keyDown(spec.code)
                            switch spec.action {
                            case .text:
                                if let text = spec.text { controller.inputAction("text", text: text) }
                            case .backspace:
                                controller.inputAction("backspace", text: "")
                            case .enter:
                                controller.inputAction("enter", text: "")
                            case .normal:
                                break
                            }
                        }
                    }
                    .onEnded { _ in
                        if pressed {
                            pressed = false
                            controller.keyUp(spec.code)
                        }
                    }
            )
            .onDisappear {
                if pressed {
                    pressed = false
                    controller.keyUp(spec.code)
                }
            }
    }

    private var labelFontSize: CGFloat {
        if spec.label.count > 4 { return 9.5 }
        if spec.label.count > 2 { return 10.5 }
        return 13
    }
}

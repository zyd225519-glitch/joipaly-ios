import SwiftUI

/// Per-game virtual gamepad settings, opened from the gear or the top menu.
struct AssistSettingsView: View {
    @ObservedObject var store: GameStore
    let game: Game
    let onClose: () -> Void

    private var current: Game {
        store.games.first(where: { $0.id == game.id }) ?? game
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("虚拟手柄设置")
                    .font(.headline)
                    .foregroundColor(.white)
                Spacer()
                Button("完成") { onClose() }
                    .foregroundColor(.accentColor)
            }
            .padding(.bottom, 10)

            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("启用虚拟手柄", isOn: gamepadBinding)
                        .foregroundColor(.white)
                        .tint(.accentColor)
                    Text("关闭后游戏画面上不显示虚拟按键；右上角齿轮和顶部菜单仍可重新打开。")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.55))

                    HStack(spacing: 22) {
                        Toggle("方向键", isOn: dpadBinding)
                        Toggle("辅助按键", isOn: keysBinding)
                    }
                    .foregroundColor(.white)
                    .tint(.accentColor)

                    separator

                    sliderBlock(title: "透明度",
                                valueText: "\(Int((current.assistOpacityValue * 100).rounded()))%",
                                binding: opacityBinding,
                                range: 0.25...0.95)

                    sliderBlock(title: "按键大小",
                                valueText: String(format: "%.1fx", current.assistKeyScale),
                                binding: scaleBinding,
                                range: 0.75...1.25)

                    separator

                    Text("按键映射")
                        .font(.subheadline)
                        .foregroundColor(.white)
                    Text("点右侧按钮，选择该虚拟键发送的键盘按键。")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.55))

                    ForEach(0..<10, id: \.self) { index in
                        keyRow(index: index)
                    }

                    Button("恢复默认布局") {
                        store.update(game) { g in
                            g.assistDPad = nil
                            g.assistKeysEnabled = nil
                            g.assistKeyCodes = nil
                            g.assistOpacity = nil
                            g.assistScale = nil
                        }
                    }
                    .foregroundColor(.accentColor)
                    .padding(.top, 4)
                }
                .padding(.vertical, 12)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.black.opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.16), lineWidth: 0.6))
    }

    private var separator: some View {
        Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.5)
    }

    private func sliderBlock(title: String, valueText: String,
                             binding: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).foregroundColor(.white)
                Spacer()
                Text(valueText).foregroundColor(.white.opacity(0.6))
            }
            Slider(value: binding, in: range)
                .tint(.accentColor)
        }
    }

    private func keyRow(index: Int) -> some View {
        let code = current.assistKeyCodeValues[index]
        return HStack {
            Text("按键 \(index + 1)")
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.8))
            Spacer()
            Menu {
                ForEach(AssistKeyCatalog.options) { option in
                    Button(option.label) { setKey(index, option.code) }
                }
            } label: {
                Text(AssistKeyCatalog.label(for: code))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.18), lineWidth: 0.5))
            }
        }
    }

    private var gamepadBinding: Binding<Bool> {
        Binding(
            get: { current.showsAssistGamepad },
            set: { value in store.update(game) { $0.assistGamepad = value } }
        )
    }

    private var dpadBinding: Binding<Bool> {
        Binding(
            get: { current.wantsAssistDPad },
            set: { value in store.update(game) { $0.assistDPad = value } }
        )
    }

    private var keysBinding: Binding<Bool> {
        Binding(
            get: { current.wantsAssistExtraKeys },
            set: { value in store.update(game) { $0.assistKeysEnabled = value } }
        )
    }

    private var opacityBinding: Binding<Double> {
        Binding(
            get: { current.assistOpacityValue },
            set: { value in store.update(game) { $0.assistOpacity = value } }
        )
    }

    private var scaleBinding: Binding<Double> {
        Binding(
            get: { Double(current.assistKeyScale) },
            set: { value in store.update(game) { $0.assistScale = value } }
        )
    }

    private func setKey(_ index: Int, _ code: Int) {
        store.update(game) { g in
            var keys = g.assistKeyCodeValues
            if index < keys.count {
                keys[index] = code
            }
            g.assistKeyCodes = keys
        }
    }
}

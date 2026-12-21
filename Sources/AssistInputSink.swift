import Foundation

/// Fixed assist-input contract shared by every game engine host.
/// Engine integrations implement this to receive virtual gamepad / full keyboard
/// input; the SwiftUI overlay never needs to know how the game is rendered.
protocol AssistInputSink: AnyObject {
    func keyDown(_ code: Int)
    func keyUp(_ code: Int)
    func tap(_ code: Int)
    func releaseAll()
    func inputAction(_ action: String, text: String)
}

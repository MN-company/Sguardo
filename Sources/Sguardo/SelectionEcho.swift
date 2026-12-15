import SwiftUI
import GazeCore

/// A brief, quiet confirmation that a key was chosen.
///
/// The app had no acknowledgement at all: the tile fired and the page changed, and if the new page
/// looked similar there was nothing to tell a deliberate selection from a misfire. For someone
/// typing without hands that is the difference between trust and constant uncertainty — and the
/// undo (Correggi) is only useful if you noticed the mistake, which requires noticing the action.
///
/// Design constraints, all from the fatigue complaint:
///
/// - **Short.** 0.9 s, and it fades rather than disappearing. Anything longer becomes a thing to
///   wait for.
/// - **Peripheral.** It sits under the composed text, not at the cursor: the eye is on the tiles,
///   and a marker near the tiles would compete with the next target.
/// - **It says what was chosen, not that something happened.** The letter, or the word. A dot
///   would confirm the mechanism, not the content.
/// - **No sound by default.** A speaking aid that beeps at every letter a hundred times a minute
///   is its own problem.
struct SelectionEcho: View {

    /// What was just chosen, or nil when nothing has been.
    let text: String?
    /// Increments on every selection, so the same character twice still animates.
    let token: Int

    @State private var visible = false

    var body: some View {
        Text(text ?? "")
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .foregroundStyle(.cyan)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.cyan.opacity(0.14)))
            .opacity(visible ? 1 : 0)
            .scaleEffect(visible ? 1 : 0.92)
            .accessibilityHidden(true)
            .onChange(of: token) { _, _ in
                withAnimation(.easeOut(duration: 0.12)) { visible = true }
                Task {
                    try? await Task.sleep(for: .milliseconds(900))
                    withAnimation(.easeIn(duration: 0.25)) { visible = false }
                }
            }
    }
}

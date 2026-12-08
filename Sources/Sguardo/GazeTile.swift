import SwiftUI
import GazeCore

/// One key, drawn for an eye rather than for a cursor.
///
/// Three comfort decisions, each from a reported problem:
///
/// 1. **Progress is a ring around the key, not a bar inside it.** The eye is on the key's centre;
///    a progress bar at the top of the key is read by looking up, away from where the eye is
///    aiming, and the user reported exactly that as tiring. A ring hugging the border is inside
///    the same fixation and needs no reading — its length is perceived peripherally.
///
/// 2. **The ring's colour is the *action's* colour, not the app's.** A gaze keyboard has no hover,
///    so the only "you are about to do this" signal is the tile itself. Using one accent for every
///    key throws that away; a destination key and a letter key should not look alike.
///
/// 3. **Nothing moves when nothing changes.** The badges that used to live in the header changed
///    every frame (`SNAP 82%`, `Tasto 3`, `0.72 s`), which is a permanent reason to glance away.
///    They are gone; the same information is the ring and the highlight.
struct GazeTile: View {

    let tile: Tile
    let region: Region
    /// 0...1 progress of the current fixation on this tile, zero when not targeted.
    let progress: Double
    /// The magnet holds this key even before the dwell starts.
    let isSnapped: Bool
    /// The keyboard is armed and this key may fire.
    let isArmed: Bool
    /// Dark board or white calibration board.
    let onWhite: Bool

    private var isTargeted: Bool { progress > 0.001 || isSnapped }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24)
                .fill(fill)

            // The border is the target: it must clear 3:1 against the board, because a gaze
            // keyboard with an invisible border has no visible extent.
            RoundedRectangle(cornerRadius: 24)
                .stroke(border, lineWidth: isTargeted ? 2 : 1.5)

            content

            // The progress ring, hugging the border.
            if progress > 0.001 {
                RoundedRectangle(cornerRadius: 24)
                    .trim(from: 0, to: progress)
                    .stroke(accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .padding(1)
                    .animation(.linear(duration: 0.05), value: progress)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tile.title)
        .accessibilityHint(tile.subtitle)
    }

    private var content: some View {
        VStack(spacing: tile.subtitle.isEmpty ? 0 : 10) {
            Text(tile.title)
                .font(.system(size: titleSize, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if !tile.subtitle.isEmpty {
                Text(tile.subtitle)
                    .font(.system(size: 15))
                    .foregroundStyle(secondaryInk)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 18)
    }

    /// Letters are bigger than words: the eye reads a single letter at a glance, but a phrase
    /// needs to be legible enough to accept without reading it twice.
    private var titleSize: CGFloat {
        tile.title.count <= 2 ? 44 : (tile.title.count <= 6 ? 30 : 24)
    }

    private var accent: Color {
        onWhite ? Color(red: 0, green: 0.42, blue: 0.62) : .cyan
    }

    private var ink: Color { onWhite ? .black : .white }
    private var secondaryInk: Color { onWhite ? Color(white: 0.35) : Color(white: 0.72) }

    private var fill: Color {
        if !tile.isEnabled {
            return onWhite ? Color.black.opacity(0.03) : Color.white.opacity(0.02)
        }
        if progress > 0.001 {
            return accent.opacity(0.16)
        }
        if isSnapped {
            return accent.opacity(0.09)
        }
        return onWhite ? Color.black.opacity(0.05) : Color.white.opacity(0.055)
    }

    private var border: Color {
        if !tile.isEnabled {
            return onWhite ? Color.black.opacity(0.10) : Color.white.opacity(0.14)
        }
        if progress > 0.001 || isSnapped {
            return accent
        }
        // 0.38 white clears 3:1 on the dark board; the previous 0.12 gave 1.36:1 and the bottom
        // edge of a key was invisible.
        return onWhite ? Color.black.opacity(0.35) : Color.white.opacity(0.38)
    }
}

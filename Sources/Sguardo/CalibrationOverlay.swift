import SwiftUI
import GazeCore

/// The calibration overlay, rebuilt around where the eye actually is.
///
/// The previous version put all its information in the top-left corner: a title, a message, a
/// status line, a hint. During calibration the user is looking at a target that moves across the
/// whole screen, so every one of those lines was read by *leaving* the target, then found again.
/// Three separate user reports came from this: "I don't know if it's working", "it says a restart
/// in four seconds and nothing happens", "I can't tell if it's paused".
///
/// The rule here is that the state must be legible **at the fixation point**. So:
///
/// - the ring around the current target carries progress, and its colour carries the phase;
/// - a one-line instruction sits directly under the target, inside the same glance;
/// - pause and error states dim everything *except* the target, so the eye has nowhere else to go;
/// - the corner keeps only what is not needed mid-glance: the counter and the escape hatch.
struct CalibrationOverlay: View {

    @ObservedObject var model: Model
    let size: CGSize

    /// The target lives at a screen fraction; these are its pixel coordinates.
    private var targetPoint: CGPoint {
        CGPoint(x: size.width * model.target.x, y: size.height * model.target.y)
    }

    private var onWhite: Bool { model.calibrationUsesWhiteBackground }

    private var ink: Color { onWhite ? .black : .white }
    private var quietInk: Color { onWhite ? Color(white: 0.35) : Color(white: 0.62) }

    /// The phase's colour: dark on white for contrast, cyan on the dark board.
    private var accent: Color { onWhite ? Color(red: 0.0, green: 0.42, blue: 0.62) : .cyan }

    var body: some View {
        ZStack {
            // Everything dims when the flow is paused or in error: a bright field behind a
            // message the user must read is the opposite of a calm screen.
            if model.calibrationPaused {
                Color.black.opacity(onWhite ? 0.06 : 0.55)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            corner

            if !model.calibrationPaused {
                targetMarker
            }
            phaseCaption
        }
    }

    // MARK: - The target

    private var targetMarker: some View {
        ZStack {
            // Halo: the region the eye is expected to be in. It grows with the measured noise, so
            // it is honest about how settled the tracker is without a separate number.
            Circle()
                .stroke(accent.opacity(onWhite ? 0.18 : 0.22), lineWidth: 2)
                .frame(width: haloDiameter, height: haloDiameter)

            // The static ring: what to look at.
            Circle()
                .stroke(accent.opacity(0.35), lineWidth: 16)
                .frame(width: 64, height: 64)

            // Progress: the arc that fills while samples are collected. This is the only
            // continuous feedback during a fixation, and it is *at* the fixation.
            Circle()
                .trim(from: 0, to: max(0.001, model.calibrationProgress))
                .stroke(accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 64, height: 64)

            // The dot itself: a small solid centre is the most precise thing the eye can aim at.
            Circle()
                .fill(ink)
                .frame(width: 12, height: 12)
                .overlay(Circle().fill(accent).frame(width: 8, height: 8))
        }
        .position(targetPoint)
        .accessibilityElement()
        .accessibilityLabel("Punto di calibrazione")
        .accessibilityValue("\(Int(model.calibrationProgress * 100))%")
    }

    private var haloDiameter: CGFloat {
        // sigma is a screen fraction; convert to pixels and keep it visible but never enormous.
        let diameter = size.width * max(0.03, model.sigma) * 2
        return min(max(72, diameter), 260)
    }

    // MARK: - The instruction, under the target

    /// One line, placed just below the target so it is inside the same fixation.
    private var phaseCaption: some View {
        VStack(spacing: 4) {
            Text(phaseTitle)
                .font(.system(size: 15, weight: .semibold))
            if let detail = phaseDetail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(quietInk)
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(onWhite ? Color.black.opacity(0.05) : Color.white.opacity(0.07))
        )
        .position(captionPosition)
        .allowsHitTesting(false)
    }

    /// Below the target, unless that would fall off the screen; then above it.
    private var captionPosition: CGPoint {
        let offset: CGFloat = 96
        let y = targetPoint.y + offset
        let clampedY = min(size.height - 48, max(48, y < size.height - 90 ? y : targetPoint.y - offset))
        let x = min(size.width - 170, max(170, targetPoint.x))
        return CGPoint(x: x, y: clampedY)
    }

    private var phaseTitle: String {
        if model.calibrationPaused { return "In pausa" }
        switch model.calibrationStage {
        case .grid(let point, let total):
            return "Guarda il punto · \(point + 1) di \(total)"
        case .moving:
            return "Segui il punto mentre salta"
        case .drift(let anchor, let total):
            return "Verifica deriva · \(anchor + 1) di \(total)"
        case .verifying(let point, let total):
            return "Verifica finale · \(point + 1) di \(total)"
        case nil:
            return model.motionActive ? "Segui il punto in movimento" : "Calibrazione"
        }
    }

    private var phaseDetail: String? {
        if model.calibrationPaused { return "Spazio per riprendere · Esc per annullare" }
        switch model.calibrationStage {
        case .moving:
            return "Lascia che l'occhio salti: il punto si ferma apposta."
        case .drift, .verifying:
            return "Tieni la testa ferma, muovi solo gli occhi."
        default:
            return nil
        }
    }

    // MARK: - The corner: only what is not needed mid-glance

    private var corner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Sguardo")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(2)
                Text("·")
                Text(model.machine.activity.label.uppercased())
                    .font(.system(size: 11, weight: .medium))
                    .tracking(1)
            }
            .foregroundStyle(quietInk)

            // Progress of the whole flow, not just the point: the counter answers "how much
            // longer", which is the question a tired user actually has.
            if let fraction = overallFraction {
                ProgressView(value: fraction)
                    .tint(accent)
                    .frame(width: 130)
                Text("\(Int(fraction * 100))% dell'intera calibrazione")
                    .font(.system(size: 10))
                    .foregroundStyle(quietInk)
            }

            Text("Spazio mette in pausa · Esc annulla")
                .font(.system(size: 10))
                .foregroundStyle(quietInk)

            if !model.foreground {
                Text("Torna a Sguardo per riprendere")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// How far through the whole calibration the user is, across stages.
    private var overallFraction: Double? {
        switch model.calibrationStage {
        case .grid(let point, let total):
            guard total > 0 else { return nil }
            // The grid is roughly three quarters of the work; the pass and the verification the
            // rest. Weighted so the bar does not jump backwards between stages.
            return 0.75 * Double(point) / Double(total)
        case .moving(let progress):
            return 0.75 + 0.10 * progress
        case .verifying(let point, let total):
            guard total > 0 else { return nil }
            return 0.85 + 0.15 * Double(point) / Double(total)
        case .drift(let anchor, let total):
            guard total > 0 else { return nil }
            return Double(anchor) / Double(total)
        case nil:
            return nil
        }
    }
}

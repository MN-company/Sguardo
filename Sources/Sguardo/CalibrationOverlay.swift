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

    /// Where the stimulus is, in screen fractions.
    ///
    /// The guided test and the motion check keep their own target variables, and the calibration
    /// keeps `target`. Reading all three here is what lets one overlay serve every flow that
    /// draws a stimulus — with a single predicate deciding *whether* to draw, instead of each
    /// flow having its own branch that can be deleted by mistake (which is what happened).
    private var stimulus: Point {
        switch model.machine.activity {
        case .guidedTest: return model.guidedTarget
        case .motionCheck: return model.target
        case .calibrating: return model.target
        case .idle: return model.target
        }
    }

    /// The target lives at a screen fraction; these are its pixel coordinates.
    private var targetPoint: CGPoint {
        CGPoint(x: size.width * stimulus.x, y: size.height * stimulus.y)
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
            //
            // Only during a calibration: the guided test and the motion check have no fixation
            // progress, and an arc that never fills would look like a stall.
            if model.machine.activity.isCalibration {
                Circle()
                    .trim(from: 0, to: max(0.001, model.calibrationProgress))
                    .stroke(accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 64, height: 64)
            }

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
        switch model.machine.activity {
        case .guidedTest: return "Prova guidata · segui il punto"
        case .motionCheck: return "Verifica movimento · segui il punto"
        default: break
        }
        switch model.calibrationStage {
        case .grid(let point, let total):
            return "Guarda il punto · \(point + 1) di \(total)"
        case .moving:
            return "Segui il punto mentre salta"
        case .drift(let anchor, let total):
            return "Verifica deriva · \(anchor + 1) di \(total)"
        case .verifying(let point, let total):
            return "\(model.residualSelectionComplete ? "Verifica finale" : "Selezione mappa") · \(point + 1) di \(total)"
        case nil:
            return model.motionActive ? "Segui il punto in movimento" : "Calibrazione"
        }
    }

    private var phaseDetail: String? {
        if model.calibrationPaused { return "Spazio per riprendere · Esc per annullare" }
        switch model.machine.activity {
        case .guidedTest, .motionCheck:
            return "Esc per uscire"
        default:
            break
        }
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

    /// How far through the whole calibration the user is. Defined on the machine, so the view
    /// and the checks share one formula.
    private var overallFraction: Double? { model.machine.activity.overallProgress }
}


/// A fixed board, using exactly the same normalized rectangles as the trial.
struct ScienceTrialOverlay: View {
    @ObservedObject var model: Model
    let size: CGSize
    private var regions: [Region] {
        model.scienceKeyCount == 9 ? CalibrationQuality.compactRegions : CalibrationQuality.spaciousRegions
    }
    private var instruction: String {
        switch model.scienceStage {
        case .introduction: return "Chiudi le impostazioni. Prova comparativa: nessun tasto invia testo."
        case .reading: return "Leggi qui: la prova misura anche le selezioni involontarie. Resta nella fascia superiore."
        case .release: return "Guarda qui fino al prossimo tasto."
        case .target: return "Guarda il centro del tasto evidenziato."
        case .finished: return "Confronto completato"
        }
    }
    var body: some View {
        ZStack {
            VStack(spacing: 10) {
                Text(instruction).font(.title2).multilineTextAlignment(.center)
                if model.scienceStage == .reading || model.scienceStage == .release {
                    Circle().fill(Color.cyan).frame(width: 14,height: 14)
                }
                ProgressView(value: model.calibrationProgress).frame(width: min(250,size.width*0.4))
                Button("Annulla") { model.cancelGuidedTest() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            .frame(width: size.width*0.94,height: size.height*0.34)
            .position(x: size.width*0.5,y: size.height*0.18)
            ForEach(regions.indices,id: \.self) { i in
                let r = regions[i]
                let active = model.scienceStage.target == i
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(active ? 0.16 : 0.04))
                    RoundedRectangle(cornerRadius: 12).stroke(active ? Color.cyan : Color.gray,lineWidth: active ? 4 : 1)
                    if active { Circle().fill(Color.cyan).frame(width: 14,height: 14) }
                    else { Text(String(i+1)).font(.title2) }
                }
                .frame(width: size.width*r.w,height: size.height*r.h)
                .position(x:size.width*(r.x+r.w/2),y:size.height*(r.y+r.h/2))
                .allowsHitTesting(false)
            }
        }
    }
}

import Foundation

/// Shareable diagnostic subset. Unknown events, arbitrary strings, frame coordinates,
/// file paths, exact timestamps, and personal text are never copied.
public enum DiagnosticSummary {
    private static let events: Set<String> = [
        "log_opened", "started", "begin", "fit_conditioning", "collection_quality",
        "validation_result", "residual_field", "saccade_result", "saccade_correction",
        "pursuit_begin", "calibration_failure_presented", "retry_fired", "retry_skipped",
        "drift_check_finished", "activity_refused", "moving_phase_refused", "drift_refused",
        "camera_started", "camera_stalled", "camera_recovered", "tracking_health",
        "repair_started", "restored", "settings_refreshed", "detail_mode", "shutdown",
        "shadow_decoder_summary", "geometry_invalidated", "profile_save_failed", "paired_tracker_validation", "science_trial_finished"
    ]
    private static let fields: Set<String> = [
        "rmse", "fit_error", "worst_error", "worst_jitter", "worst_hit_rate", "rows",
        "region_hit_rates", "lambda", "sigma_amplification", "inlier_fraction", "dof",
        "median_spread", "latency_ms", "agreement", "usable_fraction", "samples", "frames_seen",
        "valid", "supports_eyes", "gain", "measured_gain", "applied", "width", "height",
        "fps", "age_ms", "processing_ms", "queue_ms", "invalid_json_values", "snap", "snap_pull",
        "comfort", "longer_dwell", "large_targets", "enabled", "sentence_assist",
        "motion_samples", "settled_samples", "eligible_frames", "missing_frames",
        "shadow_candidates", "baseline_activations", "independent_experts", "fusion_available",
        "paired_frames", "fused_frames", "fusion_candidates", "compact_supported", "science_candidates",
        "target_trials", "baseline_correct", "previous_correct", "science_correct", "baseline_false", "previous_false", "science_false"
    ]
    public static func encode(logs: [Data]) throws -> Data {
        var rows: [[String: Any]] = []
        var skipped = 0
        for data in logs.prefix(12) {
            for line in data.split(separator: 10) {
                guard rows.count < 6000 else { break }
                guard line.count < 65536,
                      let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                      let event = object["event"] as? String, events.contains(event) else { skipped += 1; continue }
                var safe: [String: Any] = ["event": event, "sequence": rows.count]
                for name in fields {
                    if let n = object[name] as? NSNumber, n.doubleValue.isFinite {
                        safe[name] = n
                    } else if let a = object[name] as? [NSNumber], a.count <= 16,
                              a.allSatisfy({ $0.doubleValue.isFinite }) {
                        safe[name] = a
                    }
                }
                if let layout = object["layout"] as? String, ["compact", "spacious", "unavailable"].contains(layout) {
                    safe["layout"] = layout
                }
                rows.append(safe)
            }
        }
        return try JSONSerialization.data(withJSONObject: ["schema": 1, "events": rows, "skipped_lines": skipped,
                                                           "truncated": rows.count >= 6000], options: [.prettyPrinted, .sortedKeys])
    }
}

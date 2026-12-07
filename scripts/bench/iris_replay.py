#!/usr/bin/env python3
"""Offline MediaPipe/OpenCV comparison on the same upright video and labels as gaze-replay."""
import argparse
import json
import subprocess
import time

import cv2
import mediapipe as mp
import numpy as np


def eye_coordinates(points, iris, left_corner, right_corner, upper, lower):
    left, right = points[left_corner], points[right_corner]
    horizontal = right - left
    width = np.linalg.norm(horizontal)
    if width < 4:
        return None
    horizontal /= width
    vertical = np.array([-horizontal[1], horizontal[0]])
    aperture = (points[lower] - points[upper]) @ vertical / width
    if aperture < 0.12:
        return None
    offset = points[iris] - (left + right) / 2
    return (offset @ horizontal / width, offset @ vertical / width)


def features(result, width, height):
    if len(result.face_landmarks) != 1 or len(result.face_landmarks[0]) != 478:
        return None
    points = np.array([(p.x * width, p.y * height) for p in result.face_landmarks[0]])
    right = eye_coordinates(points, 468, 33, 133, 159, 145)
    left = eye_coordinates(points, 473, 362, 263, 386, 374)
    if right is None or left is None or not result.facial_transformation_matrixes:
        return None
    matrix = result.facial_transformation_matrixes[0]
    rotation = matrix[:3, :3]
    rotation = rotation / np.linalg.norm(rotation, axis=0)
    pitch = np.arctan2(rotation[2, 1], rotation[2, 2])
    yaw = np.arctan2(-rotation[2, 0], np.hypot(rotation[0, 0], rotation[1, 0]))
    roll = np.arctan2(rotation[1, 0], rotation[0, 0])
    if abs(yaw) >= 0.6 or abs(pitch) >= 0.5 or abs(roll) >= 0.4:
        return None
    x_min, y_min = points[:468].min(axis=0)
    x_max, y_max = points[:468].max(axis=0)
    vector = np.array([1.0, *right, *left, yaw, pitch, roll,
                       (x_min + x_max) / (2 * width) - 0.5,
                       (y_min + y_max) / (2 * height) - 0.5,
                       (x_max - x_min) / width - 0.4])
    return vector if np.all(np.isfinite(vector)) else None


def video_pts(path):
    data = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_frames",
        "-show_entries", "frame=best_effort_timestamp_time", "-of", "json", path
    ], text=True)
    pts = np.array([float(frame["best_effort_timestamp_time"])
                    for frame in json.loads(data)["frames"]])
    if len(pts) == 0 or np.any(np.diff(pts) < 0):
        raise ValueError("Video has no monotonically indexed frames")
    return pts - pts[0]


def compare(fit, validation, ridge):
    x, y = zip(*fit)
    xv, yv = zip(*validation)
    x, y, xv, yv = map(np.array, (x, y, xv, yv))
    for label, columns in (
        ("combined", range(11)), ("eyes", range(5)), ("pose", [0, *range(5, 11)])
    ):
        a, b = x[:, columns], xv[:, columns]
        penalty = np.eye(a.shape[1]) * ridge
        penalty[0, 0] = 1e-8
        coefficients = np.linalg.solve(a.T @ a + penalty, a.T @ y)
        error = np.linalg.norm(b @ coefficients - yv, axis=1)
        yield label, np.sqrt(np.mean(error**2)), np.max(error)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("video")
    parser.add_argument("manifest")
    parser.add_argument("model")
    args = parser.parse_args()
    with open(args.manifest, encoding="utf-8") as file:
        manifest = json.load(file)
    if manifest.get("orientation", 1) != 1:
        parser.error("Use an upright, unmirrored video and orientation 1.")
    intervals = sorted(manifest["fixations"], key=lambda item: item["start"])
    pts = video_pts(args.video)
    frames = [0 for _ in intervals]
    observations = [[] for _ in intervals]
    delays = []
    video = cv2.VideoCapture(args.video)
    if not video.isOpened():
        parser.error("Could not decode video with OpenCV.")
    options = mp.tasks.vision.FaceLandmarkerOptions(
        base_options=mp.tasks.BaseOptions(model_asset_path=args.model),
        running_mode=mp.tasks.vision.RunningMode.VIDEO,
        num_faces=2, output_facial_transformation_matrixes=True,
    )
    index, previous_ms = 0, -1
    try:
        with mp.tasks.vision.FaceLandmarker.create_from_options(options) as landmark:
            for seconds in pts:
                ok, bgr = video.read()
                if not ok:
                    raise RuntimeError("OpenCV frame count differs from ffprobe timestamps")
                while index < len(intervals) and seconds >= intervals[index]["end"]:
                    index += 1
                if index == len(intervals):
                    break
                millis = max(previous_ms + 1, round(float(seconds) * 1000))
                previous_ms = millis
                image = mp.Image(image_format=mp.ImageFormat.SRGB,
                                 data=cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB))
                before = time.perf_counter()
                result = landmark.detect_for_video(image, millis)
                vector = features(result, image.width, image.height)
                lag_ms = (time.perf_counter() - before) * 1000
                if seconds >= intervals[index]["start"]:
                    frames[index] += 1
                    delays.append(lag_ms)
                    if vector is not None:
                        observations[index].append(vector)
    finally:
        video.release()

    print(f"MediaPipe {mp.__version__}; OpenCV {cv2.__version__}; CPU; video mode")
    print("phase,start_s,end_s,target_x,target_y,frames,valid")
    buckets = {"calibration": [], "validation": []}
    for item, total, valid in zip(intervals, frames, observations):
        print(f'{item["phase"]},{item["start"]},{item["end"]},{item["x"]},{item["y"]},{total},{len(valid)}')
        if len(valid) >= 12:
            buckets[item["phase"]].append((np.mean(valid, axis=0), [item["x"], item["y"]]))
    if delays:
        print(f"Processing median {np.median(delays):.1f} ms; p95 {np.percentile(delays, 95):.1f} ms")
    if len(buckets["calibration"]) < 9 or len(buckets["validation"]) < 5             or sum(map(len, buckets.values())) != len(intervals):
        raise SystemExit("At least 12 valid frames per interval are required. No accuracy result.")
    print("ridge,signal,rmse,max_error")
    for ridge in [0.02, 0.002, 0.0002, 0.00002]:
        for label, rmse, worst in compare(buckets["calibration"], buckets["validation"], ridge):
            print(f"{ridge:.5f},{label},{rmse:.4f},{worst:.4f}")


if __name__ == "__main__":
    main()

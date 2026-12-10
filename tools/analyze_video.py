"""Inspect an OBS test recording. Requires Pillow, numpy, imageio_ffmpeg.

Streams a small grayscale copy for frame statistics, then exports selected full
resolution frames. Pixel stability here is post-encode stability, not proof that
the underlying GPU filter or every unsupported configuration is safe.
"""
import argparse
import json
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / '.runtime/python-deps'))
import imageio_ffmpeg


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('video', type=Path)
    parser.add_argument('--output', type=Path, default=Path('artifacts/analysis'))
    parser.add_argument('--fps', type=float, default=30, help='Nominal FPS used for frame-index labels')
    parser.add_argument('--mae-threshold', type=float, default=0.05,
                        help='Adjacent grayscale MAE threshold; this is a motion heuristic')
    parser.add_argument('--min-still-seconds', type=float, default=1.0)
    parser.add_argument('--frames', default='', help='Extra comma-separated frame indices to export')
    args = parser.parse_args()
    if args.fps <= 0 or args.min_still_seconds <= 0 or args.mae_threshold < 0:
        parser.error('FPS/still duration must be positive and MAE threshold must be nonnegative')
    args.output.mkdir(parents=True, exist_ok=True)
    ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
    command = [ffmpeg, '-v', 'error', '-i', str(args.video), '-an', '-vf',
               'scale=320:180', '-pix_fmt', 'gray', '-fps_mode', 'passthrough', '-f', 'rawvideo', '-']
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    records, previous, last = [], None, None
    while True:
        raw = process.stdout.read(320 * 180)
        if not raw:
            break
        if len(raw) != 320 * 180:
            raise RuntimeError('Partial video frame')
        frame = np.frombuffer(raw, dtype=np.uint8)
        delta = np.abs(frame.astype(np.int16) - previous.astype(np.int16)) if previous is not None else None
        records.append({'frame': len(records), 'time_s': round(len(records) / args.fps, 6),
                        'mean': round(float(frame.mean()), 6), 'max': int(frame.max()),
                        'changed_pixels': int(np.count_nonzero(delta)) if delta is not None else None,
                        'mae': round(float(delta.mean()), 6) if delta is not None else None})
        previous, last = frame.copy(), frame.copy()
    error = process.stderr.read().decode('utf-8', errors='replace')
    if process.wait() != 0:
        raise RuntimeError(error)
    nonblack = [r['frame'] for r in records if r['max'] > 5]
    if not records:
        raise RuntimeError('No video frames decoded')
    active_changes = [r['frame'] for r in records if (r['mae'] or 0) > args.mae_threshold]
    first = nonblack[0] if nonblack else None
    last_change = active_changes[-1] if active_changes else None
    exact_suffix_start = len(records) - 1
    while exact_suffix_start > 0 and records[exact_suffix_start]['changed_pixels'] == 0:
        exact_suffix_start -= 1
    report = {'video': args.video.name, 'fps_assumed': args.fps, 'frames': len(records),
              'duration_from_frames_s': len(records) / args.fps,
              'motion_mae_threshold': args.mae_threshold,
              'first_nonblack_frame': first, 'first_nonblack_time_s': first / args.fps if first is not None else None,
              'last_change_above_threshold_frame': last_change,
              'last_change_above_threshold_time_s': last_change / args.fps if last_change is not None else None,
              'pixel_identical_scaled_suffix_frame': exact_suffix_start,
              'pixel_identical_scaled_suffix_time_s': exact_suffix_start / args.fps,
              'tail_30s_max_mae': max(r['mae'] or 0 for r in records[-round(args.fps * 30):])}
    # Packet PTS are sorted into presentation order (H.264 uses B-frames). They
    # are FFmpeg-normalized timestamps and can differ slightly from n / FPS.
    packet_result = subprocess.run([ffmpeg, '-v', 'error', '-i', str(args.video),
        '-map', '0:v:0', '-c', 'copy', '-f', 'framehash', '-'],
        capture_output=True, text=True, check=True)
    time_base = None
    presentation_times = []
    for line in packet_result.stdout.splitlines():
        if line.startswith('#tb 0:'):
            numerator, denominator = line.split(':', 1)[1].strip().split('/')
            time_base = int(numerator) / int(denominator)
        elif line and not line.startswith('#'):
            presentation_times.append(int(line.split(',')[2]))
    presentation_times.sort()
    if len(presentation_times) == len(records) and time_base is not None:
        report['normalized_pts_s'] = {
            'first_frame': presentation_times[0] * time_base,
            'first_nonblack': presentation_times[first] * time_base if first is not None else None,
            'last_change_above_threshold': presentation_times[last_change] * time_base if last_change is not None else None,
            'last_frame': presentation_times[-1] * time_base,
        }
    if last_change is not None:
        report['stable_tail_max_adjacent_mae'] = max((r['mae'] or 0 for r in records[last_change + 1:]), default=0)
    # A clock normally changes at least every few video frames. One-second
    # low-motion runs reveal repeated hold/resume phases without presuming a
    # single final freeze. They do not measure small cursor movements reliably.
    runs, run_start = [], 0
    for index in range(1, len(records) + 1):
        end_run = index == len(records) or (records[index]['mae'] or 0) > args.mae_threshold
        if end_run:
            run_end = index - 1
            if run_end - run_start + 1 >= args.min_still_seconds * args.fps:
                runs.append({'start_frame': run_start, 'end_frame': run_end,
                             'start_time_s': run_start / args.fps,
                             'end_time_s': (run_end + 1) / args.fps,
                             'black': max(r['max'] for r in records[run_start:run_end + 1]) <= 5,
                             'max_adjacent_mae': max((r['mae'] or 0 for r in records[run_start + 1:run_end + 1]), default=0)})
            run_start = index
    report['low_motion_runs_min_seconds'] = args.min_still_seconds
    report['low_motion_runs'] = runs
    (args.output / 'frame-stats.json').write_text(json.dumps(records), encoding='utf-8')
    (args.output / 'report.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
    selected = {0, 480, 600, 900, 1020, 1050, 1060, 1061, 1062, 1080, 1200, 3000, len(records) - 1}
    selected.update(int(value.strip()) for value in args.frames.split(',') if value.strip())
    selected.update(range(0, len(records), max(1, round(args.fps * 10))))
    for run in runs:
        for boundary in (run['start_frame'], run['end_frame']):
            selected.update(range(max(0, boundary - 1), boundary + 2))
    if first is not None:
        selected.update(range(max(0, first - 2), first + 3))
    if last_change is not None:
        selected.update(range(max(0, last_change - 2), last_change + 3))
    selected = sorted(n for n in selected if 0 <= n < len(records))
    filter_expression = '+'.join(f'eq(n\\,{n})' for n in selected)
    export = [ffmpeg, '-v', 'error', '-i', str(args.video), '-an', '-vf',
              f'select={filter_expression}', '-fps_mode', 'passthrough', '-y', str(args.output / 'frame-%03d.png')]
    subprocess.run(export, check=True)
    sheet = Image.new('RGB', (480 * 3, 300 * ((len(selected) + 2) // 3)), '#222222')
    painter = ImageDraw.Draw(sheet)
    for index, n in enumerate(selected):
        path = args.output / f'frame-{index + 1:03d}.png'
        img = Image.open(path).convert('RGB')
        img.thumbnail((480, 270))
        x, y = (index % 3) * 480, (index // 3) * 300
        sheet.paste(img, (x, y + 25))
        painter.text((x + 5, y + 5), f'frame {n} / {n / args.fps:.3f}s', fill='white')
    sheet.save(args.output / 'contact-sheet.png')
    (args.output / 'selected-frames.json').write_text(json.dumps(selected), encoding='utf-8')
    print(json.dumps(report, indent=2), flush=True)


if __name__ == '__main__':
    main()

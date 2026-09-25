# Archerry

Run the tracker with:

```bash
.venv/bin/python motion_tracker.py --source path/to/video.mp4
```

The player opens in a large, laptop-friendly primary view. Use the visible
buttons or keyboard shortcuts in the right-hand control rail:

- `f` toggles full screen.
- `1` shows the original video with tracking overlays.
- `2` shows the stabilised previous frame.
- `3` shows the background residual.
- `4` shows the current grayscale frame.
- `5` shows all four diagnostic views together; `v` cycles through them.
- `space` pauses or resumes; `.` advances one frame while paused.
- `j` / `l` or the arrow keys seek backward / forward five seconds.

To launch directly in full screen or in the diagnostic grid:

```bash
.venv/bin/python motion_tracker.py --source path/to/video.mp4 --fullscreen
.venv/bin/python motion_tracker.py --source path/to/video.mp4 --view grid
```

## Analysing recorded or uploaded clips from an app

Run the tracker on the finished file and read the report:

```bash
.venv/bin/python motion_tracker.py --source clip.mov --headless --report result.json
```

- Analyse a recording only after it has been finalised. A `.mov`/`.mp4` that
  is still being written has no index yet and cannot be opened.
- The report is always written, atomically, and always carries `status`.
  On failure it is `{"status": "error", "error": "...", "shots": []}` and the
  process exits non-zero, so a "preparing highlights" screen can stop waiting
  and show the error. `"shots": []` with `status: "ok"` means the clip was
  analysed and no arrow was found.
- Times (`*_seconds`, `path_seconds`) are the frames' presentation
  timestamps (`"timestamps": "container"`), so they stay correct on
  variable-frame-rate phone recordings; use them to cut highlights.
- Coordinates are in display orientation: the file's rotation tag has already
  been applied (`rotation_applied_degrees`) and `source_size` is the size of
  the picture as it is shown. `landing_normalized` is relative to that size.
- `warnings` flags footage that is too small to track reliably. Record at
  1080p or higher; below 720p an arrow is only a couple of pixels wide.

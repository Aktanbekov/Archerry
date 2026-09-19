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

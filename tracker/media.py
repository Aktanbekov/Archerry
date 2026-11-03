"""
Where the test videos are.

session1.mp4, example_videos/ and the IMG_*.MOV clips are too large for git
and live outside the project, in ARCHERRY_MEDIA when that is set, else in
~/Code/code/archerry-media. A clip found in neither is looked for in the repo
root, where they used to be.

  ARCHERRY_MEDIA=/Volumes/clips .venv/bin/python tracker/shot_regression.py
"""

import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT = Path("~/Code/code/archerry-media").expanduser()


def media_dir():
    """The folder the test videos are expected in."""
    configured = os.environ.get("ARCHERRY_MEDIA")
    return Path(configured).expanduser() if configured else DEFAULT


def media_path(name):
    """A test video by its name relative to the media folder, such as
    "session1.mp4" or "example_videos/EX1/EX1-1.mp4". With ARCHERRY_MEDIA
    set, only that folder is used; otherwise the default folder, then the
    repo root. A clip found nowhere is given in the media folder, so that a
    message about it says where it should be."""
    if os.environ.get("ARCHERRY_MEDIA"):
        return media_dir() / name
    for base in (DEFAULT, ROOT):
        if (base / name).exists():
            return base / name
    return DEFAULT / name

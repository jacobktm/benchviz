"""Shared cross-cutting utilities for the benchviz application."""

from __future__ import annotations

import os

#: Environment variable that relocates every runtime data file (SQLite database,
#: OpenBenchmarking cache, PTS clone, lock files, generated exports) outside the
#: application tree.
DATA_DIR_ENV = "BENCHVIZ_DATA_DIR"

#: Directory name used inside the project root when ``BENCHVIZ_DATA_DIR`` is unset.
DEFAULT_DATA_DIR_NAME = "instance"


def project_root() -> str:
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def data_dir() -> str:
    """Return the root directory for all runtime data.

    Defaults to ``<project_root>/instance`` so a plain checkout keeps working.
    Set ``BENCHVIZ_DATA_DIR`` to keep data separate from the installed app, e.g.
    app in ``/srv/hub-app/benchviz`` and data in ``/srv/hub-store/benchviz``.
    """
    override = os.environ.get(DATA_DIR_ENV, "").strip()
    if override:
        return os.path.abspath(os.path.expanduser(override))
    return os.path.join(project_root(), DEFAULT_DATA_DIR_NAME)


def ensure_data_dir(*parts: str) -> str:
    """Return a path under :func:`data_dir`, creating it (and parents) if needed."""
    path = os.path.join(data_dir(), *parts)
    os.makedirs(path, exist_ok=True)
    return path


def data_path(*parts: str, create_parent: bool = False) -> str:
    """Return a path under :func:`data_dir`, optionally creating its parent."""
    path = os.path.join(data_dir(), *parts)
    if create_parent:
        os.makedirs(os.path.dirname(path), exist_ok=True)
    return path

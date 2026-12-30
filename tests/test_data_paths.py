"""Tests for the runtime data directory (app/data split support).

Covers the default ``<project root>/instance`` layout and the ``BENCHVIZ_DATA_DIR``
override used by installs that keep the application and its data on separate trees.
"""

import os
import tempfile
import unittest
from unittest.mock import patch

from app._util import (
    DATA_DIR_ENV,
    DEFAULT_DATA_DIR_NAME,
    data_dir,
    data_path,
    ensure_data_dir,
    project_root,
)
from app.ob_cache_sync._paths import (
    default_index_path,
    default_ob_cache_dir,
    default_pts_clone_dir,
    default_pts_user_path,
)

PATH_ENV_VARS = (DATA_DIR_ENV, "BENCHVIZ_PTS_CLONE_DIR", "BENCHVIZ_PTS_USER_PATH", "BENCHVIZ_DB_PATH")


def _clear_path_env():
    """Patch os.environ so the path helpers use their defaults."""
    return patch.dict(os.environ, {key: "" for key in PATH_ENV_VARS}, clear=False)


class TestDataDirectory(unittest.TestCase):
    def test_defaults_to_instance_under_project_root(self):
        with _clear_path_env():
            self.assertEqual(data_dir(), os.path.join(project_root(), DEFAULT_DATA_DIR_NAME))

    def test_env_override_relocates_data_dir(self):
        with tempfile.TemporaryDirectory() as tmp:
            with patch.dict(os.environ, {DATA_DIR_ENV: tmp}):
                self.assertEqual(data_dir(), os.path.abspath(tmp))

    def test_env_override_relocates_cache_paths(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.abspath(tmp)
            with _clear_path_env(), patch.dict(os.environ, {DATA_DIR_ENV: root}):
                self.assertEqual(
                    str(default_pts_clone_dir()), os.path.join(root, "phoronix-test-suite"),
                )
                self.assertEqual(str(default_ob_cache_dir()), os.path.join(root, "ob-cache"))
                self.assertEqual(str(default_index_path()), os.path.join(root, "ob_cache_index.json"))
                self.assertEqual(str(default_pts_user_path()), os.path.join(root, "pts-user"))

    def test_explicit_project_root_keeps_in_tree_layout(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.abspath(tmp)
            with _clear_path_env():
                self.assertEqual(
                    str(default_ob_cache_dir(root)),
                    os.path.join(root, DEFAULT_DATA_DIR_NAME, "ob-cache"),
                )

    def test_data_path_creates_parent_on_request(self):
        with tempfile.TemporaryDirectory() as tmp:
            with patch.dict(os.environ, {DATA_DIR_ENV: tmp}):
                path = data_path("nested", "benchmarks.db", create_parent=True)
                self.assertTrue(os.path.isdir(os.path.dirname(path)))
                self.assertFalse(os.path.exists(path))

    def test_ensure_data_dir_creates_directory(self):
        with tempfile.TemporaryDirectory() as tmp:
            with patch.dict(os.environ, {DATA_DIR_ENV: tmp}):
                path = ensure_data_dir("exports")
                self.assertTrue(os.path.isdir(path))
                self.assertEqual(path, os.path.join(os.path.abspath(tmp), "exports"))

    def test_database_uses_data_dir_when_not_overridden(self):
        from app import create_app

        with tempfile.TemporaryDirectory() as tmp:
            with _clear_path_env(), patch.dict(os.environ, {DATA_DIR_ENV: tmp}):
                app = create_app()
                expected = os.path.join(os.path.abspath(tmp), "benchmarks.db")
                self.assertTrue(
                    app.config["SQLALCHEMY_DATABASE_URI"].endswith(expected),
                    app.config["SQLALCHEMY_DATABASE_URI"],
                )
                self.assertTrue(os.path.exists(expected))

    def test_explicit_db_path_still_wins(self):
        from app import create_app

        with tempfile.TemporaryDirectory() as tmp:
            db_file = os.path.join(tmp, "explicit.db")
            with patch.dict(os.environ, {"BENCHVIZ_DB_PATH": db_file}):
                app = create_app()
                self.assertTrue(
                    app.config["SQLALCHEMY_DATABASE_URI"].endswith(db_file),
                    app.config["SQLALCHEMY_DATABASE_URI"],
                )


if __name__ == "__main__":
    unittest.main()

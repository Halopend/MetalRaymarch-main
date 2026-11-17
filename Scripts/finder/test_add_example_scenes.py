"""Test scene import and access recovery without opening permission dialogs."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location(
    'add_examples', Path(__file__).with_name('add-example-scenes.py'))
script = importlib.util.module_from_spec(spec)
spec.loader.exec_module(script)


class SceneImportTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.source = self.root / 'A "quoted" scene.thresh'
        self.source.write_bytes(b'scene contents')
        self.destination = self.root / 'examples'
        self.destination.mkdir()
        self.target = self.destination / self.source.name
        destination_patch = patch.object(script, 'DESTINATION', self.destination)
        destination_patch.start()
        self.addCleanup(destination_patch.stop)
        dialog_patch = patch.object(script, 'dialog')
        self.dialog = dialog_patch.start()
        self.addCleanup(dialog_patch.stop)

    def deny_source(self):
        original_open = Path.open

        def open_path(path, *args, **kwargs):
            if path == self.source:
                raise PermissionError(1, 'Operation not permitted', str(path))
            return original_open(path, *args, **kwargs)

        return patch.object(Path, 'open', open_path)

    def authorize(self, command, **kwargs):
        self.assertEqual(command[:3], [
            '/usr/bin/swift', str(script.ACCESS_HELPER), str(self.source)])
        self.staged = Path(command[3])
        self.staged.write_bytes(b'scene contents')
        return subprocess.CompletedProcess(command, 0, '', '')

    def run_import(self):
        return script.main([str(self.source)])

    def test_readable_scene_does_not_prompt(self):
        with patch.object(script.subprocess, 'run') as helper:
            self.assertEqual(self.run_import(), 0)
        helper.assert_not_called()
        self.assertEqual(self.target.read_bytes(), b'scene contents')

    def test_denied_scene_imports_authorized_copy_and_cleans_up(self):
        with self.deny_source(), patch.object(
                script.subprocess, 'run', side_effect=self.authorize):
            self.assertEqual(self.run_import(), 0)
        self.assertEqual(self.target.read_bytes(), b'scene contents')
        self.assertFalse(self.staged.parent.exists())
        self.assertEqual(self.source.read_bytes(), b'scene contents')

    def test_existing_example_needs_no_source_permission(self):
        self.target.write_bytes(b'existing example')
        with self.deny_source(), patch.object(script.subprocess, 'run') as helper:
            self.run_import()
        helper.assert_not_called()
        self.assertEqual(self.target.read_bytes(), b'existing example')

    def test_cancel_and_helper_failure_leave_no_example(self):
        for status, detail in [(2, ''), (1, 'The selected scene is unavailable')]:
            with self.subTest(status=status), self.deny_source(), patch.object(
                    script.subprocess, 'run', return_value=subprocess.CompletedProcess(
                        [], status, '', detail)):
                self.assertEqual(self.run_import(), 1)
            self.assertFalse(self.target.exists())
            self.assertIn('cancelled' if status == 2 else detail,
                          self.dialog.call_args[0][0])

    def test_concurrent_example_is_not_overwritten(self):
        def authorize_and_race(command, **kwargs):
            result = self.authorize(command, **kwargs)
            self.target.write_bytes(b'concurrent example')
            return result

        with self.deny_source(), patch.object(
                script.subprocess, 'run', side_effect=authorize_and_race):
            self.assertEqual(self.run_import(), 1)
        self.assertEqual(self.target.read_bytes(), b'concurrent example')
        self.assertFalse(self.staged.parent.exists())

    def test_failed_write_removes_partial_example_and_staging(self):
        def failed_write(src, dst):
            dst.write(b'partial')
            raise OSError('Disk full')

        with self.deny_source(), patch.object(
                script.subprocess, 'run', side_effect=self.authorize), patch.object(
                script.shutil, 'copyfileobj', side_effect=failed_write):
            self.assertEqual(self.run_import(), 1)
        self.assertFalse(self.target.exists())
        self.assertFalse(self.staged.parent.exists())

    def test_destination_denial_does_not_prompt_for_source(self):
        original_open = Path.open

        def open_path(path, *args, **kwargs):
            if path == self.target:
                raise PermissionError(1, 'Operation not permitted', str(path))
            return original_open(path, *args, **kwargs)

        with patch.object(Path, 'open', open_path), patch.object(
                script.subprocess, 'run') as helper:
            self.assertEqual(self.run_import(), 1)
        helper.assert_not_called()


if __name__ == '__main__':
    unittest.main()

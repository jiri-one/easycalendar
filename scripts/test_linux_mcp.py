#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import contextlib
import io
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import linux_mcp as mcp


class McpLauncherTests(unittest.TestCase):
    def setUp(self):
        tests = mcp.ROOT / '.ai/mcp/launcher-tests'
        tests.mkdir(parents=True, exist_ok=True)
        directory = tempfile.TemporaryDirectory(dir=tests)
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.state = self.root / '.ai/launcher'
        self.flutter = self.root / 'flutter'
        self.sdk = {'dart': 'test'}
        self.builds = 0
        self.git('init', '-q')
        for name in mcp.REQUIRED:
            self.write(name, 'initial')
        self.commit()

    def git(self, *args):
        subprocess.run(['git', '-C', str(self.root), *args], check=True)

    def commit(self):
        self.git('add', '--', *mcp.REQUIRED)
        self.git('-c', 'user.name=Launcher Test', '-c', 'user.email=launcher@example.invalid',
                 'commit', '-qm', 'Test snapshot', '--allow-empty')

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
        return path

    def fake_build(self, _state, files, _flutter, _env, target):
        self.builds += 1
        bundle = target / 'bundle'
        executable = bundle / mcp.BINARY
        executable.parent.mkdir(parents=True)
        executable.write_bytes(files[mcp.ENTRY_POINT][1])
        executable.chmod(0o755)
        snapshot = bundle / mcp.SNAPSHOT
        snapshot.parent.mkdir(parents=True)
        snapshot.touch()
        return bundle

    def current(self):
        with patch.object(mcp, 'build_release', self.fake_build):
            return mcp.ensure_current(self.root, self.state, self.flutter, self.sdk, {})

    def test_build_uses_committed_content_and_requires_the_full_bundle(self):
        first = self.current()
        self.write(mcp.ENTRY_POINT, 'uncommitted')
        self.assertEqual(self.current(), first)
        self.assertEqual(first.read_text(encoding='utf-8'), 'initial')
        self.commit()
        second = self.current()
        self.assertNotEqual(second, first)
        self.assertEqual(second.read_text(encoding='utf-8'), 'uncommitted')
        self.commit()
        self.assertEqual(self.current(), second)
        self.assertEqual(self.builds, 2)
        (second.parents[1] / mcp.SNAPSHOT).unlink()
        self.assertEqual(self.current(), second)
        self.assertEqual(self.builds, 3)

    def test_failed_build_keeps_stdio_clean_and_executes_last_good_release(self):
        existing = self.current()
        self.write(mcp.ENTRY_POINT, 'failing')
        self.commit()
        with contextlib.ExitStack() as stack:
            stack.enter_context(patch.object(mcp, 'ROOT', self.root))
            stack.enter_context(patch.object(mcp, 'sdk_stamp', side_effect=RuntimeError('test failure')))
            execv = stack.enter_context(patch.object(mcp.os, 'execv'))
            stack.enter_context(patch.object(mcp, 'hold'))
            out = stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            err = stack.enter_context(contextlib.redirect_stderr(io.StringIO()))
            self.assertEqual(mcp.main(['--state-dir', str(self.state)]), 0)
            self.assertEqual(out.getvalue(), '')
            self.assertIn('last good', err.getvalue())
            execv.assert_called_once_with(existing, [str(existing)])

    def test_cache_miss_executes_the_previous_bundle_while_building_in_background(self):
        existing = self.current()
        self.write(mcp.ENTRY_POINT, 'new')
        self.commit()
        with contextlib.ExitStack() as stack:
            stack.enter_context(patch.object(mcp, 'ROOT', self.root))
            stack.enter_context(patch.object(mcp, 'sdk_stamp', return_value=(self.flutter, self.sdk)))
            build = stack.enter_context(patch.object(mcp, 'ensure_current'))
            background = stack.enter_context(patch.object(mcp, 'start_background_build'))
            execv = stack.enter_context(patch.object(mcp.os, 'execv'))
            stack.enter_context(patch.object(mcp, 'hold'))
            out = stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            self.assertEqual(mcp.main(['--state-dir', str(self.state)]), 0)
            build.assert_not_called()
            background.assert_called_once_with(self.state)
            execv.assert_called_once_with(existing, [str(existing)])
            self.assertEqual(out.getvalue(), '')

    def test_install_creates_only_the_command_symlink(self):
        prefix = self.root / 'prefix'
        with patch.object(mcp, 'ROOT', self.root):
            link = mcp.install(prefix)
            self.assertEqual(mcp.install(prefix), link)
        self.assertEqual(link.resolve(), self.root / 'scripts/linux_mcp.py')
        self.assertEqual(list(prefix.glob('**/*')), [prefix / 'bin', link])


if __name__ == '__main__':
    unittest.main()

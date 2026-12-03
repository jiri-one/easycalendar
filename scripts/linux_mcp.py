#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import argparse
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from linux_desktop import (
    FLUTTER_FLAGS, LAUNCH_ERRORS, ROOT, activate, build_environment, find_flutter,
    find_sdk, fingerprint, hold, last_good_binary, source_snapshot,
)


NAME = 'easycalendar-mcp'
ENTRY_POINT = 'app/bin/easycalendar_mcp.dart'
BINARY = 'bin/easycalendar_mcp'
SNAPSHOT = 'lib/libdartaoteasycalendar_mcp.so'
REQUIRED = (
    ENTRY_POINT, 'app/pubspec.yaml', 'app/pubspec.lock', 'app/lib/mcp/server.dart',
    'app/lib/platform/linux_passwords.dart',
    'scripts/linux_mcp.py', 'scripts/linux_desktop.py',
)
INPUTS = (
    *REQUIRED, 'app/lib/core', 'app/lib/data', 'app/lib/mcp',
    'app/lib/platform/calendar_control.dart', 'app/lib/platform/linux_time_zone.dart',
    'app/lib/platform/calendar_files.dart',
)


def sdk_stamp(root, env):
    flutter = find_flutter(root, env).resolve()
    dart = flutter.with_name('dart')
    sdk = flutter.parent / 'cache/dart-sdk'
    version = sdk / 'version'
    if not version.is_file() or not dart.is_file():
        flutter, info = find_sdk(root, env)
        return flutter, info
    stamp = {'flutter': str(flutter)}
    for entry in (flutter, sdk / 'bin/dart', version, flutter.parent / 'internal/engine.version'):
        stat = entry.stat()
        stamp[str(entry)] = [stat.st_mtime_ns, stat.st_size]
    return flutter, stamp


def release_ready(release):
    return (
        not release.is_symlink()
        and (release / 'ready.json').is_file()
        and (release / SNAPSHOT).is_file()
        and os.access(release / BINARY, os.X_OK)
    )


def build_release(state, files, flutter, env, target):
    source = state / 'source'
    log_path = state / 'build.log'
    with log_path.open('w') as log:
        try:
            if source.exists():
                shutil.rmtree(source)
            for name, (_, contents) in files.items():
                if not name.startswith('app/'):
                    continue
                path = source / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(contents)
            app = source / 'app'
            for command in (
                [flutter, *FLUTTER_FLAGS, 'pub', 'get', '--enforce-lockfile'],
                [flutter.with_name('dart'), 'build', 'cli', '-t', Path(ENTRY_POINT).relative_to('app'),
                 '-o', target],
            ):
                subprocess.run(command, cwd=app, env=env, stdout=log,
                               stderr=subprocess.STDOUT, check=True)
            bundle = target / 'bundle'
            if not all((bundle / file).is_file() for file in (BINARY, SNAPSHOT)):
                raise RuntimeError('Dart did not build the MCP executable.')
            return bundle
        except LAUNCH_ERRORS as error:
            print(error, file=log)
            raise RuntimeError(f'EasyCalendar MCP build failed. See {log_path}.') from error


def ensure_current(root, state, flutter, sdk, env):
    state.mkdir(parents=True, exist_ok=True)
    with (state / 'build.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for _ in range(3):
            files = source_snapshot(root, INPUTS, REQUIRED)
            key = fingerprint(files, sdk)
            release = state / 'releases' / key
            if release_ready(release):
                activate(state, release, release_ready)
                return release / BINARY
            release.parent.mkdir(exist_ok=True)
            with tempfile.TemporaryDirectory(prefix='pending-', dir=release.parent) as directory:
                bundle = build_release(state, files, flutter, env, Path(directory))
                if fingerprint(source_snapshot(root, INPUTS, REQUIRED), sdk) != key:
                    continue
                (bundle / 'ready.json').write_text(json.dumps({'fingerprint': key}) + '\n',
                                                  encoding='utf-8')
                if release.exists() and not release.is_symlink():
                    shutil.rmtree(release)
                bundle.replace(release)
            activate(state, release, release_ready)
            return release / BINARY
    raise RuntimeError('Committed inputs changed during the MCP build. Try again.')


def install(prefix):
    link = prefix / 'bin' / NAME
    link.parent.mkdir(parents=True, exist_ok=True)
    script = ROOT / 'scripts/linux_mcp.py'
    if link.is_symlink() and link.resolve() == script:
        return link
    link.symlink_to(script)
    return link


def start_background_build(state):
    with (state / 'launcher.log').open('a') as log:
        subprocess.Popen(
            [sys.executable, str(ROOT / 'scripts/linux_mcp.py'),
             '--build-only', '--state-dir', str(state)],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=log,
            start_new_session=True,
        )


def main(argv=None):
    parser = argparse.ArgumentParser(description='EasyCalendar MCP stdio server from the current commit')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--install', action='store_true', help='Build and install the launcher symlink')
    mode.add_argument('--build-only', action='store_true', help='Build without starting the server')
    mode.add_argument('--status', action='store_true', help='Check for a build of the committed inputs')
    parser.add_argument('--prefix', type=Path, default=Path.home() / '.local')
    parser.add_argument('--state-dir', type=Path, default=ROOT / '.ai/mcp/launcher')
    args = parser.parse_args(argv)
    state = args.state_dir.expanduser().resolve()
    stdio = not (args.status or args.build_only or args.install)
    rebuild = False
    try:
        try:
            env = build_environment(state)
            flutter, sdk = sdk_stamp(ROOT, env)
            if args.status or stdio:
                key = fingerprint(source_snapshot(ROOT, INPUTS, REQUIRED), sdk)
                release = state / 'releases' / key
                ready = release_ready(release)
                if args.status:
                    print(json.dumps({'current': ready, 'fingerprint': key}))
                    return 0
                binary = release / BINARY if ready else last_good_binary(
                    state, BINARY, release_ready,
                )
                rebuild = not ready and binary is not None
            else:
                binary = None
            if binary is None:
                binary = ensure_current(ROOT, state, flutter, sdk, env)
        except LAUNCH_ERRORS as error:
            binary = None if not stdio else last_good_binary(
                state, BINARY, release_ready,
            )
            if binary is None:
                raise
            print(f'{error}\nRunning the last good EasyCalendar MCP release.', file=sys.stderr)
        if args.install:
            print(install(args.prefix.expanduser().resolve()))
        elif args.build_only:
            print(binary)
        else:
            hold(binary.parents[1])
            if rebuild:
                try:
                    start_background_build(state)
                except OSError as error:
                    print(f'Could not start the EasyCalendar MCP build: {error}', file=sys.stderr)
            os.execv(binary, [str(binary)])
        return 0
    except LAUNCH_ERRORS as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())

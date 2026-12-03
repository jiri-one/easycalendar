#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import argparse
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
APP_ID = 'one.jiri.easycalendar'
REMINDER_ID = f'{APP_ID}.Reminders'
RELEASE_FD = 'EASYCALENDAR_RELEASE_FD'
BINARY = 'easycalendar'
LAUNCHER = 'scripts/linux_desktop.py'
BRANDING = 'branding/icon.svg'
DESKTOP = f'share/applications/{APP_ID}.desktop'
ICON = f'share/icons/hicolor/scalable/apps/{APP_ID}.svg'
INPUTS = (
    'app/.metadata', 'app/pubspec.yaml', 'app/pubspec.lock', 'app/l10n.yaml',
    'app/analysis_options.yaml', 'app/lib', 'app/linux', 'app/assets', 'assets',
    BRANDING, LAUNCHER,
)
REQUIRED_INPUTS = (
    'app/.metadata', 'app/pubspec.yaml', 'app/pubspec.lock', 'app/l10n.yaml',
    'app/lib/main.dart', 'app/linux/CMakeLists.txt', BRANDING, LAUNCHER,
)
BUNDLE_FILES = (
    BINARY, 'lib/libapp.so', 'lib/libflutter_linux_gtk.so', 'data/icudtl.dat',
    'data/flutter_assets/AssetManifest.bin', DESKTOP, ICON,
)
LAUNCH_ERRORS = (OSError, RuntimeError, ValueError, subprocess.CalledProcessError)
FLUTTER_FLAGS = ('--no-version-check', '--suppress-analytics')


def notify(message, error=False):
    command = shutil.which('notify-send')
    if command:
        try:
            subprocess.run(
                [command, '--app-name=EasyCalendar', f'--icon={APP_ID}',
                 '--urgency=critical' if error else '--urgency=normal',
                 'EasyCalendar', message],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
            )
        except OSError:
            pass


def build_environment(state):
    env = os.environ.copy()
    for key, name in (
        ('XDG_CONFIG_HOME', 'config'), ('XDG_DATA_HOME', 'data'),
        ('XDG_CACHE_HOME', 'cache'), ('TMPDIR', 'tmp'), ('PUB_CACHE', 'cache/pub'),
    ):
        path = state / name
        path.mkdir(parents=True, exist_ok=True)
        env[key] = str(path)
    env['FLUTTER_SUPPRESS_ANALYTICS'] = 'true'
    return env


def with_build_tools(env):
    path = env.get('PATH', os.defpath)
    tools = ('cmake', 'ninja')
    if all(shutil.which(tool, path=path) for tool in tools):
        return env
    sdk_cmake = Path.home() / 'Android/Sdk/cmake'
    candidates = sorted(
        sdk_cmake.glob('*/bin'),
        key=lambda directory: tuple(map(int, re.findall(r'\d+', directory.parent.name))),
        reverse=True,
    )
    for directory in candidates:
        extended = os.pathsep.join((str(directory), path))
        if all(shutil.which(tool, path=extended) for tool in tools):
            return {**env, 'PATH': extended}
    raise RuntimeError('CMake and Ninja are required. On Arch Linux, run sudo pacman -S cmake ninja.')


def find_flutter(root, env):
    search_path = env.get('PATH', os.defpath)
    explicit = env.get('EASYCALENDAR_FLUTTER_BIN')
    candidates = [explicit] if explicit else [
        root / '.fvm/flutter_sdk/bin/flutter',
        Path.home() / 'snap/flutter/common/flutter/bin/flutter',
        'flutter', Path.home() / '.local/bin/flutter', Path.home() / 'flutter/bin/flutter',
        Path.home() / 'development/flutter/bin/flutter', '/opt/flutter/bin/flutter',
    ]
    for candidate in candidates:
        executable = shutil.which(str(candidate), path=search_path) if candidate else None
        if executable:
            return Path(executable)
    raise RuntimeError('Flutter SDK was not found. Set EASYCALENDAR_FLUTTER_BIN.')


def find_sdk(root, env):
    executable = find_flutter(root, env)
    output = subprocess.check_output(
        [executable, *FLUTTER_FLAGS, '--version', '--machine'], env=env, text=True,
    )
    info = json.loads(output)
    if not info.get('flutterRoot') or not info.get('frameworkVersion'):
        raise RuntimeError('Flutter did not report its SDK root and framework version.')
    return Path(info['flutterRoot']) / 'bin/flutter', info


def source_snapshot(root, inputs=INPUTS, required=REQUIRED_INPUTS):
    git = ['git', '-C', str(root)]
    output = subprocess.check_output(
        [*git, 'ls-tree', '-r', '-z', '--full-tree', 'HEAD', '--', *inputs],
    )
    entries = {}
    for entry in output.split(b'\0')[:-1]:
        metadata, name_bytes = entry.split(b'\t', 1)
        mode, kind, object_id = metadata.split()
        name = os.fsdecode(name_bytes)
        path = Path(name)
        if path.is_absolute() or {'..', '.ai', '.git', 'private'} & set(path.parts):
            raise RuntimeError(f'Disallowed path in the committed build inputs: {name}')
        if kind != b'blob' or mode not in (b'100644', b'100755'):
            raise RuntimeError(f'Build inputs must be regular files: {name}')
        entries[name] = (mode, object_id)
    for name in required:
        if name not in entries:
            raise RuntimeError(f'Missing committed build input: {name}')

    blobs = subprocess.check_output(
        [*git, 'cat-file', '--batch'],
        input=b''.join(object_id + b'\n' for _, object_id in entries.values()),
    )
    stream = io.BytesIO(blobs)
    files = {}
    for name, (mode, object_id) in entries.items():
        header = stream.readline().split()
        if len(header) != 3 or header[:2] != [object_id, b'blob']:
            raise RuntimeError(f'Cannot read committed build input: {name}')
        size = int(header[2])
        data = stream.read(size)
        if len(data) != size or stream.read(1) != b'\n':
            raise RuntimeError(f'Incomplete committed build input: {name}')
        files[name] = (mode, data)
    return files


def fingerprint(files, sdk):
    digest = hashlib.sha256()
    digest.update(json.dumps(sdk, sort_keys=True).encode())
    digest.update(platform.machine().encode())
    for name, (mode, data) in sorted(files.items()):
        digest.update(os.fsencode(name) + b'\0' + mode + hashlib.sha256(data).digest())
    return digest.hexdigest()


def build_snapshot(state, files, flutter, env):
    source = state / 'source'
    log_path = state / 'build.log'
    with log_path.open('w') as log:
        try:
            env = with_build_tools(env)
            # Flutter generates files in the source tree that can outlive removed inputs.
            if source.exists():
                shutil.rmtree(source)
            for name, (mode, contents) in files.items():
                if name == LAUNCHER:
                    continue
                path = source / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(contents)
                if mode == b'100755':
                    path.chmod(0o755)
            for args in (
                ['pub', 'get', '--enforce-lockfile'],
                ['build', 'linux', '--release', '--no-pub'],
            ):
                subprocess.run(
                    [str(flutter), *FLUTTER_FLAGS, *args],
                    cwd=source / 'app', env=env, stdout=log, stderr=subprocess.STDOUT,
                    check=True,
                )
            bundles = list((source / 'app/build/linux').glob('*/release/bundle'))
            if len(bundles) != 1:
                raise RuntimeError('Expected one Linux release bundle.')
            bundle = bundles[0]
            if missing := missing_bundle_file(bundle):
                raise RuntimeError(f'Incomplete Linux release bundle. Missing {missing}.')
        except LAUNCH_ERRORS as error:
            print(error, file=log)
            raise RuntimeError(f'Build failed. {error}\nBuild log: {log_path}') from error
    return bundle


def missing_bundle_file(directory):
    return next((name for name in BUNDLE_FILES if not (directory / name).is_file()), None)


def release_ready(release):
    return (
        not release.is_symlink()
        and (release / 'ready.json').is_file()
        and os.access(release / BINARY, os.X_OK)
        and missing_bundle_file(release) is None
    )


def last_good_binary(state, binary=BINARY, ready=release_ready):
    current = state / 'current'
    if current.is_symlink():
        directory = state / current.readlink()
        if directory.parent == state / 'releases' and ready(directory):
            return directory / binary
    releases = sorted(
        (path for path in (state / 'releases').glob('*')
         if re.fullmatch(r'[0-9a-f]{64}', path.name) and ready(path)),
        key=lambda path: path.stat().st_mtime_ns,
        reverse=True,
    )
    if releases:
        return releases[0] / binary
    return None


def activate(state, release, ready=release_ready):
    with (state / 'releases.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        current = state / 'current'
        target = release.relative_to(state)
        changed = not current.is_symlink() or current.readlink() != target
        if changed:
            pending = state / 'current.new'
            pending.unlink(missing_ok=True)
            pending.symlink_to(target, target_is_directory=True)
            pending.replace(current)
        releases = sorted(
            (path for path in release.parent.iterdir()
             if re.fullmatch(r'[0-9a-f]{64}', path.name) and ready(path)),
            key=lambda path: path.stat().st_mtime_ns,
            reverse=True,
        )
        for old in releases[3:]:
            if old != release and not in_use(old):
                shutil.rmtree(old)
        return changed


def hold(release):
    # The lease survives exec so pruning cannot remove a running bundle.
    lease = os.open(release / 'lease', os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(lease, fcntl.LOCK_SH)
        os.set_inheritable(lease, True)
    except OSError:
        os.close(lease)
        raise
    return lease


def close_inherited_leases():
    for path in Path('/proc/self/fd').iterdir():
        try:
            target = str(path.readlink())
            if (int(path.name) >= 3 and '/.ai/desktop/releases/' in target
                    and target.endswith('/lease')):
                os.close(int(path.name))
        except FileNotFoundError:
            pass
    os.environ.pop(RELEASE_FD, None)


def launch(state, binary=None, arguments=()):
    close_inherited_leases()
    if not state.is_dir():
        raise RuntimeError('No installed EasyCalendar release. Open EasyCalendar first.')
    # Activation may prune old releases while another process is starting.
    with (state / 'releases.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_SH)
        if binary is None or not release_ready(binary.parent):
            binary = last_good_binary(state)
        if binary is None:
            raise RuntimeError('No installed EasyCalendar release. Open EasyCalendar first.')
        lease = hold(binary.parent)
    os.environ[RELEASE_FD] = str(lease)
    os.environ['EASYCALENDAR_LAUNCHER'] = str(ROOT / LAUNCHER)
    try:
        os.execv(binary, [str(binary), *arguments])
    finally:
        os.close(lease)
        os.environ.pop(RELEASE_FD, None)


def restart_reminders():
    command = shutil.which('gdbus')
    if command is None:
        return
    try:
        owner = subprocess.run(
            [command, 'call', '--session', '--dest', 'org.freedesktop.DBus',
             '--object-path', '/org/freedesktop/DBus', '--method',
             'org.freedesktop.DBus.GetNameOwner', REMINDER_ID, '--timeout', '2'],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=3,
        )
        match = re.fullmatch(r"\('(:[0-9]+\.[0-9]+)',\)\s*", owner.stdout)
        if owner.returncode != 0 or match is None:
            return
        # A unique name cannot autostart a service that has already exited.
        subprocess.run(
            [command, 'call', '--session', '--dest', match[1], '--object-path',
             '/one/jiri/easycalendar/Reminders/Control', '--method',
             f'{REMINDER_ID}.Control.RestartWhenIdle', '--timeout', '2'],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3,
        )
    except (OSError, subprocess.TimeoutExpired):
        pass


def in_use(release):
    try:
        lease = os.open(release / 'lease', os.O_RDWR)
    except FileNotFoundError:
        return False
    try:
        fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    finally:
        os.close(lease)
    return False


def ensure_current(root, state, flutter, sdk, env):
    state.mkdir(parents=True, exist_ok=True)
    with (state / 'build.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for attempt in range(3):
            files = source_snapshot(root)
            key = fingerprint(files, sdk)
            release = state / 'releases' / key
            if release_ready(release):
                if activate(state, release):
                    restart_reminders()
                return release / BINARY
            if attempt == 0:
                notify('Building the current version of EasyCalendar.')
            bundle = build_snapshot(state, files, flutter, env)
            if fingerprint(source_snapshot(root), sdk) != key:
                continue
            release.parent.mkdir(exist_ok=True)
            with tempfile.TemporaryDirectory(prefix='pending-', dir=release.parent) as directory:
                pending = Path(directory)
                shutil.copytree(bundle, pending, dirs_exist_ok=True)
                (pending / 'ready.json').write_text(json.dumps({
                    'fingerprint': key, 'flutter': sdk['frameworkVersion'],
                    'inputs': sorted(files),
                }, indent=2) + '\n', encoding='utf-8')
                if release.is_dir() and not release.is_symlink():
                    if in_use(release):
                        raise RuntimeError('The incomplete release is still running. Close it first.')
                    shutil.rmtree(release)
                pending.replace(release)
            activate(state, release)
            restart_reminders()
            return release / BINARY
    raise RuntimeError('Committed inputs kept changing during the build. Launch EasyCalendar again.')


def desktop_quote(value):
    escaped = value.replace('\\', '\\\\')
    for char in ('"', '`', '$'):
        escaped = escaped.replace(char, '\\' + char)
    return '"' + escaped.replace('\\', '\\\\').replace('%', '%%') + '"'


def install(root, prefix, release):
    launcher = prefix / 'bin' / BINARY
    desktop = prefix / DESKTOP
    icon = prefix / ICON
    target = root / LAUNCHER
    if launcher.exists() or launcher.is_symlink():
        if not launcher.is_symlink() or launcher.resolve() != target:
            raise RuntimeError(f'Launcher already belongs to another installation: {launcher}')
    else:
        launcher.parent.mkdir(parents=True, exist_ok=True)
        launcher.symlink_to(target)
    for directory in (desktop.parent, icon.parent):
        directory.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(release / ICON, icon)
    values = {
        'Exec': f'{desktop_quote(str(launcher))} %F',
        'TryExec': str(launcher).replace('\\', '\\\\'),
    }
    lines = []
    for line in (release / DESKTOP).read_text(encoding='utf-8').splitlines():
        key, _, _ = line.partition('=')
        lines.append(f'{key}={values[key]}' if key in values else line)
    desktop.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    config = os.environ.get('XDG_CONFIG_HOME')
    config_home = Path(config) if config and Path(config).is_absolute() else Path.home() / '.config'
    autostart = config_home / 'autostart' / f'{REMINDER_ID}.desktop'
    autostart.parent.mkdir(parents=True, exist_ok=True)
    autostart.write_text('\n'.join((
        '[Desktop Entry]', 'Type=Application', 'Name=EasyCalendar Reminders',
        f'Exec={desktop_quote(str(launcher))} --reminders',
        f'TryExec={values["TryExec"]}', 'Terminal=false', 'NoDisplay=true',
        'StartupNotify=false', '',
    )), encoding='utf-8')
    for command, path in (
        ('desktop-file-validate', desktop),
        ('desktop-file-validate', autostart),
        ('update-desktop-database', desktop.parent),
    ):
        if executable := shutil.which(command):
            subprocess.run([executable, str(path)], check=True)
    return desktop


def report_error(message):
    print(f'EasyCalendar: {message}', file=sys.stderr)
    notify(message, error=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description='EasyCalendar: current local Linux build')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--install', action='store_true', help='Install for the current user')
    mode.add_argument('--build-only', action='store_true', help='Build without opening a window')
    mode.add_argument('--status', action='store_true', help='Check for a build of the committed inputs')
    mode.add_argument('--reminders', action='store_true', help='Run reminders from the last good release')
    parser.add_argument('--prefix', type=Path, default=Path.home() / '.local')
    parser.add_argument('files', type=Path, nargs='*')
    args = parser.parse_args(argv)
    if args.reminders and args.files:
        parser.error('--reminders does not accept calendar files')
    state = ROOT / '.ai/desktop'
    try:
        if args.reminders:
            launch(state, arguments=('--reminders',))
            return 0
        try:
            env = build_environment(state)
            flutter, sdk = find_sdk(ROOT, env)
            if args.status:
                key = fingerprint(source_snapshot(ROOT), sdk)
                print(json.dumps({
                    'current': release_ready(state / 'releases' / key),
                    'source': str(ROOT), 'fingerprint': key,
                }))
                return 0
            binary = ensure_current(ROOT, state, flutter, sdk, env)
        except LAUNCH_ERRORS as error:
            binary = None if args.status else last_good_binary(state)
            if binary is None:
                raise
            report_error(f'{error}\nUsing the last good release.')
        if args.install:
            print(install(ROOT, args.prefix.expanduser().resolve(), binary.parent))
        elif args.build_only:
            print(binary)
        else:
            files = [str(path.expanduser().absolute()) for path in args.files]
            launch(state, binary, files)
        return 0
    except LAUNCH_ERRORS as error:
        if args.reminders:
            print(f'EasyCalendar: {error}', file=sys.stderr)
        else:
            report_error(str(error))
        return 1


if __name__ == '__main__':
    sys.exit(main())

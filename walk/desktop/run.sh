#!/bin/sh
# Host only. Keep guest scripts as data, including on every error path.
set -eu
umask 077
exec python3 -I -B - "$0" "$@" <<'PY'
import hashlib
import io
import ipaddress
import json
import os
from pathlib import Path
import re
import signal
import subprocess as sp
import sys
import tarfile
import tempfile
import time
import uuid

# new-to-kempt-delayed runs setup in a visible Terminal window and holds
# Chrome's prompt until setup asks for Return.
STORIES = ('new-to-kempt', 'new-to-kempt-delayed')


def require(ok):
    if not ok:
        raise ValueError('incomplete walk')


def private(path):
    info = path.lstat()
    require(not path.is_symlink() and path.is_dir() and info.st_uid == os.getuid()
            and not info.st_mode & 0o077)


def read(path):
    require(not path.is_symlink() and path.is_file())
    return path.read_bytes()


def payload(desktop, candidate, run):
    pins = json.loads(read(candidate/'pins.json'))
    require(set(pins) == {'revision', 'starter', 'tool', 'build', 'setup'})
    for key in ('revision', 'starter'):
        require(re.fullmatch('[0-9a-f]{40}', pins[key]))
    require(re.fullmatch('[a-z][a-z0-9-]*', pins['tool']))
    build = pins['tool'] + '_darwin_arm64.tar.gz'
    files = {'lib.sh': read(desktop.parent/'lib.sh'), 'guest.sh': read(desktop/'guest.sh'),
             'pins.json': json.dumps(pins).encode()}
    for name, key in ((build, 'build'), ('setup.sh', 'setup')):
        data = read(candidate/name)
        require(data and hashlib.sha256(data).hexdigest() == pins[key])
        files[name] = data
    (run/'pins.json').write_bytes(files['pins.json'])
    # Archive exactly the bytes hashed above, never a candidate directory.
    archive = io.BytesIO()
    with tarfile.open(fileobj=archive, mode='w') as bundle:
        for name, data in files.items():
            entry = tarfile.TarInfo(name)
            entry.size = len(data)
            entry.mode = 0o600
            bundle.addfile(entry, io.BytesIO(data))
    return archive.getvalue()


def call(*args, timeout=30, data=None, output=sp.PIPE):
    return sp.run(args, input=data, stdout=output, stderr=sp.DEVNULL,
                  timeout=timeout, check=True).stdout


def inventory():
    rows = json.loads(call('tart', 'list', '--format', 'json'))
    require(isinstance(rows, list))
    return {row['Name']: row['State'].lower() for row in rows if row['Source'].lower() == 'local'}


def connect(vm, name, spare, run, marker):
    deadline = time.monotonic() + 180
    while time.monotonic() < deadline:
        require(vm.poll() is None)
        try:
            ip = str(ipaddress.IPv4Address(call('tart', 'ip', name, timeout=5).decode().strip()))
            ssh = ['ssh', '-F', '/dev/null', '-T', '-i', str(spare/'identity'),
                   '-o', 'BatchMode=yes', '-o', 'IdentityAgent=none', '-o', 'IdentitiesOnly=yes',
                   '-o', 'ForwardAgent=no', '-o', 'ClearAllForwardings=yes',
                   '-o', 'StrictHostKeyChecking=yes', '-o', 'HostKeyAlias=walk-guest',
                   '-o', 'GlobalKnownHostsFile=/dev/null', '-o', 'UpdateHostKeys=no',
                   '-o', 'UserKnownHostsFile=' + str(run/'known_hosts'),
                   '-o', 'ConnectTimeout=5', 'walk@' + ip]
            probe = call(*ssh, '/usr/local/libexec/walk-guest probe', timeout=10)
        except (sp.CalledProcessError, sp.TimeoutExpired):
            time.sleep(2)
            continue
        require(probe == (marker + ' ready\n').encode() and vm.poll() is None)
        return ssh
    raise TimeoutError


def collect(ssh, name, run):
    complete = True
    for artifact in ('steps.tsv', 'identity.json', 'video.mp4'):
        part = run/(artifact + '.part')
        try:
            with part.open('xb') as out:
                call(*ssh, f'cd {name} && test -f finalized/READY && '
                     f'test ! -L finalized/{artifact} && cat finalized/{artifact}',
                     output=out, timeout=120)
            require(part.stat().st_size)
            part.rename(run/artifact)
        except (OSError, ValueError, sp.SubprocessError):
            complete = False
            part.unlink(missing_ok=True)
    return complete


def cleanup(name, vm, base):
    if vm is not None:
        try:
            call('tart', 'stop', name, timeout=60)
        except (OSError, sp.SubprocessError):
            pass  # Already stopped is fine only if deletion and inventory agree.
        try:
            vm.wait(timeout=15)
        except sp.TimeoutExpired:
            vm.kill()
            vm.wait(timeout=10)
    try:
        call('tart', 'delete', name, timeout=60)
    finally:
        remaining = inventory()
    require(name not in remaining and remaining.get(base) == 'stopped')


def main():
    require(len(sys.argv) == 5 and sys.argv[2] in STORIES)
    story = sys.argv[2]
    desktop = Path(sys.argv[1]).resolve().parent
    candidate, output = map(Path, sys.argv[3:])
    spare = Path(os.environ['WALK_SPARE'])
    require(spare.is_absolute())
    private(spare)
    private(output)
    run = Path(tempfile.mkdtemp(prefix=story + '-', dir=output.resolve()))
    print('Private run:', run, flush=True)
    data = payload(desktop, candidate, run)
    config = json.loads(read(spare/'spare.json'))
    base, marker = config['base'], config['marker']
    require(re.fullmatch('[a-zA-Z0-9][a-zA-Z0-9_.-]*', base))
    require(re.fullmatch('[a-zA-Z0-9_-]+', marker))
    require(re.fullmatch('ssh-ed25519 [A-Za-z0-9+/]+=*', config['host_key']))
    (run/'known_hosts').write_text('walk-guest ' + config['host_key'] + '\n')
    require((spare/'identity').is_file() and not (spare/'identity').is_symlink())
    host = call('ioreg', '-rd1', '-c', 'IOPlatformExpertDevice').decode()
    actual = re.findall(r'"IOPlatformUUID"\s*=\s*"([0-9a-fA-F-]+)"', host)
    require(len(actual) == 1 and uuid.UUID(actual[0]) == uuid.UUID(config['uuid']))

    name = 'walk-' + uuid.uuid4().hex
    lock = spare/'active'
    owned = dispatched = interrupted = False
    vm = None
    step = 'ownership'

    def interrupt(*_):
        nonlocal interrupted
        interrupted = True
        # Never lose the clone's exit status or interrupt evidence and cleanup.
        if step in ('startup', 'story'):
            raise InterruptedError

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupt)
    try:
        with lock.open('x') as owner:
            owner.write(name + '\n')
    except FileExistsError:
        print('Unresolved walk: inspect WALK_SPARE/active before retrying', file=sys.stderr)
        return 1
    passed = False
    try:
        step = 'inventory'
        local = inventory()
        # Sibling clones can share the pinned image key and marker.
        require(all(state == 'stopped' for state in local.values()))
        require(local.get(base) == 'stopped' and name not in local and not interrupted)
        step = 'clone'
        call('tart', 'clone', base, name, timeout=300)
        owned = True
        require(not interrupted)
        step = 'boot'
        vm = sp.Popen(['tart', 'run', '--no-graphics', '--no-clipboard', name],
                      stdin=sp.DEVNULL, stdout=sp.DEVNULL, stderr=sp.DEVNULL)
        step = 'startup'
        require(not interrupted)
        ssh = connect(vm, name, spare, run, marker)
        local = inventory()
        require(local.get(base) == 'stopped' and local.get(name) == 'running')
        require(all(key == name or state == 'stopped' for key, state in local.items()))
        require(vm.poll() is None)
        step = 'story'
        dispatched = True
        call(*ssh, f'umask 077 && mkdir {name} && cd {name} && tar -xf - && '
             f'sh guest.sh {story} {marker}', data=data, output=sp.DEVNULL, timeout=1800)
        passed = True
    finally:
        failed_at = step
        step = 'finalize'
        try:
            if dispatched:
                complete = collect(ssh, name, run)
                if passed and not complete:
                    failed_at = 'evidence'
                    passed = False
        finally:
            try:
                if owned:
                    cleanup(name, vm, base)
                elif failed_at == 'clone':
                    # A failed clone may have left a partial VM or hit a collision.
                    # Never infer ownership from presence alone.
                    require(name not in inventory())
            except Exception:
                print('Cleanup unconfirmed; inspect retained clone:', name, file=sys.stderr)
                raise
            lock.unlink()
        if not passed or interrupted:
            print('Incomplete:', failed_at, file=sys.stderr)
            (run/'failure').write_text(failed_at + '\n')
    return int(not passed or interrupted)


try:
    sys.exit(main())
except Exception:
    # Never surface guest output, SSH diagnostics, configuration or raw URLs.
    sys.exit('Desktop walk incomplete')
PY

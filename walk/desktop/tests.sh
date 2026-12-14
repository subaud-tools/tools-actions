#!/bin/sh
set -eu
umask 077
root=$(mktemp -d "$PWD/.desktop.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
if [ "${1-}" = handoff ]; then
    # Compile only the pure verdict, never the guest or framework imports.
    [ -f walk/desktop/Guest.swift ] || { echo 'FAIL: missing handoff verdict'; exit 1; }
    cp walk/desktop/Guest.swift "$root/check.swift"
    cat >> "$root/check.swift" <<'SWIFT'
let expected = Routes(provider: "https://auth.example.invalid/start", page: "http://127.0.0.1:3333/session/start")
let pinned = Pins(revision: String(repeating: "a", count: 40), starter: String(repeating: "b", count: 40),
                  tool: "kempt", build: String(repeating: "c", count: 64), setup: String(repeating: "d", count: 64))
for unsafe in ["", expected.provider + "?state=hidden", "https://localhost/start"] {
    if Routes(provider: unsafe, page: expected.page).valid() { print("FAIL: unsafe expectation"); exit(1) }
}
let session = "subaud-start/start"
// The old two stills passed even without openings or prompt evidence.
var stills = SequenceProof(dialogs: 1, prompts: 1)
stills.frame(.terminal, at: 1)
stills.frame(.page, at: 2)
if stills.complete { exit(1) }
func sequence(skip: Scene? = nil, reversed: Bool = false, brief: Scene? = nil, split: Bool = false) -> SequenceProof {
    var proof = SequenceProof(dialogs: 1, prompts: 1)
    var now = 0.0
    for scene in [Scene.terminalOpening, .dialog(0), .prompt(0), .pageOpening, .page, .terminal] {
        if reversed && scene == .dialog(0) { proof.action(scene, at: now) }
        if scene != skip {
            for _ in 0..<(scene == brief ? 1 : 5) {
                now += 0.15
                proof.frame(scene, at: now)
                if split { proof.gap() }
            }
        }
        now += 0.05
        if scene == .dialog(0) || scene == .prompt(0) { proof.action(scene, at: now) }
        proof.gap()
    }
    return proof
}
let recorded = sequence()
if sequence(brief: .terminalOpening).complete || sequence(brief: .pageOpening).complete {
    print("FAIL: one opening still passed")
    exit(1)
}
if sequence(brief: .terminal).complete || sequence(brief: .dialog(0)).complete || sequence(split: true).complete { exit(1) }
guard recorded.complete, !sequence(reversed: true).complete, !sequence(skip: .dialog(0)).complete,
      !sequence(skip: .prompt(0)).complete, !sequence(skip: .pageOpening).complete,
      !sequence(skip: .terminalOpening).complete, !sequence(skip: .page).complete else { exit(1) }
var outOfOrder = recorded
outOfOrder.frame(.terminal, at: 0.1)
if outOfOrder.complete { exit(1) }
let good = Observation(terminal: session, page: expected.page, loadedSession: session,
                       destination: expected.provider + "?code=private-fixture", candidate: pinned, video: true, sequence: recorded)
func verdict(_ o: Observation) -> String? { o.verdict(expected, pinned) }
func reject(_ change: (inout Observation) -> Void) {
    var other = good
    change(&other)
    if verdict(other) != nil { exit(1) }
}
reject { $0.terminal = nil } // Process alone, no matching Ghostty window.
reject { $0.page = "http://127.0.0.1:3333/other" }
reject { $0.loadedSession = "other/start" }
reject { $0.destination = "https://auth.example.invalid.attacker.invalid/start" }
reject { $0.destination = expected.provider + "/other" }
reject { $0.candidate.build = String(repeating: "e", count: 64) }
reject { $0.video = false }
reject { $0.sequence = stills }
guard let result = verdict(good), result == "Sign-in reached, completion not tested." else { exit(1) }
print(result)
SWIFT
    TMPDIR="$root" swift -module-cache-path "$root/modules" -D SYNTHETIC "$root/check.swift" > "$root/result" 2>&1 || { cat "$root/result"; exit 1; }
    if grep -q 'private-fixture' "$root/result"; then echo 'FAIL: private parameter escaped'; exit 1; fi
    grep -Fx 'Sign-in reached, completion not tested.' "$root/result"
    exit 0
fi
[ "${1-}" = lifecycle ] || exit 2
mkdir "$root/bin" "$root/spare" "$root/out" "$root/candidate" "$root/desktop"
# Only these executables exist on the controller's PATH. No inherited SSH,
# Tart, home or login settings; even a missing fake cannot fall through.
ln -s "$(command -v python3)" "$root/bin/python3"
printf 'exit 99\n' > "$root/lib.sh"
printf 'exit 99\n' > "$root/desktop/guest.sh"
cat > "$root/bin/fake" <<'PY'
#!/usr/bin/env python3
import json, os, sys, tarfile, time
from pathlib import Path
root = Path(os.environ['WALK_SPARE']).parent
mode = os.environ['CASE']
vm = root/'vm'
cmd, *args = sys.argv

def log(event):
    with (root/'events').open('a') as f:
        print(event, file=f)

if cmd.endswith('ioreg'):
    if mode == 'host': sys.exit(0)
    print('    "IOPlatformUUID" = "12345678-1234-1234-1234-123456789abc"')
elif cmd.endswith('tart'):
    action = args[0]
    log(action)
    if action == 'list':
        rows = [dict(Source='local', Name='clean', State='running' if mode == 'busy' else 'stopped')]
        if mode == 'foreign' or (mode == 'late' and vm.exists()): rows.append(dict(Source='local', Name='other', State='running'))
        if vm.exists():
            rows.append(dict(Source='local', Name=vm.read_text(), State='running'))
        print(json.dumps(rows))
    elif action == 'clone':
        assert args[1] == 'clean' and args[2].startswith('walk-')
        vm.write_text(args[2])
        sys.exit(mode == 'collision')
    else:
        assert vm.read_text() in args
        if action == 'run':
            assert args == ['run', '--no-graphics', '--no-clipboard', vm.read_text()]
            assert os.path.samefile('/dev/null', '/dev/stdin')
            log('isolated-launch')
            while vm.exists() and not (root/'stop').exists(): time.sleep(.02)
        elif action == 'ip': print('192.168.64.2')
        elif action == 'stop': (root/'stop').touch()
        elif action == 'delete' and mode == 'denied': sys.exit(1)
        elif action == 'delete' and mode != 'retained': vm.unlink()
elif cmd.endswith('ssh'):
    assert 'StrictHostKeyChecking=yes' in args and 'IdentityAgent=none' in args
    assert 'walk@192.168.64.2' in args
    hosts = next(x.split('=',1)[1] for x in args if x.startswith('UserKnownHostsFile='))
    assert Path(hosts).read_text() == 'walk-guest ssh-ed25519 AAAA\n'
    remote = args[-1]
    if remote.endswith(' probe'):
        log('probe')
        print('other ready' if mode == 'wrong' else 'fixture dark' if mode == 'dark' else 'fixture ready')
    elif 'tar -x' in remote:
        log('dispatch')
        assert remote.endswith('sh guest.sh new-to-kempt fixture')
        with tarfile.open(mode='r|', fileobj=sys.stdin.buffer) as bundle:
            assert sorted(m.name for m in bundle) == ['guest.sh','kempt_darwin_arm64.tar.gz','lib.sh','pins.json','setup.sh']
        log('received')
        sys.exit(mode == 'failure')
    elif 'finalized/' in remote:
        if mode == 'unfinished' and 'test -f finalized/READY' in remote: sys.exit(1)
        name = remote.split('/')[-1]
        log(name)
        print('safe ' + name)
    else: sys.exit(1)
PY
chmod +x "$root/bin/fake"
for command in tart ssh ioreg; do ln -s fake "$root/bin/$command"; done
cat > "$root/spare/spare.json" <<'EOF2'
{"uuid":"12345678-1234-1234-1234-123456789abc","base":"clean","marker":"fixture","host_key":"ssh-ed25519 AAAA"}
EOF2
: > "$root/spare/identity"
printf abc > "$root/candidate/kempt_darwin_arm64.tar.gz"
printf abc > "$root/candidate/setup.sh"
printf private > "$root/candidate/ignored"
digest=ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
cat > "$root/candidate/pins.json" <<EOF2
{"revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","starter":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","tool":"kempt","build":"$digest","setup":"$digest"}
EOF2
fail() { echo "FAIL: $*" >&2; cat "$root/events" >&2; exit 1; }
run() {
    : > "$root/events"
    rm -f "$root/stop"
    rc=0
    env -i PATH="$root/bin" WALK_SPARE="$root/spare" CASE="$1" /bin/sh "$root/desktop/run.sh" new-to-kempt "$root/candidate" "$root/out" > "$root/result" 2>&1 || rc=$?
    if [ "$1" = success ]; then [ "$rc" = 0 ] || fail 'clean run failed'
    else [ "$rc" != 0 ] || fail "$1 passed"; fi
}
: > "$root/events"
[ -f walk/desktop/run.sh ] || fail 'no lifecycle controller to verify the target'
cp walk/desktop/run.sh "$root/desktop/"
for mode in host busy foreign; do
    run "$mode"
    if grep -qx clone "$root/events"; then fail "unsafe $mode clone"; fi
done
for mode in wrong dark late; do
    run "$mode"
    grep -qx probe "$root/events" && ! grep -qx dispatch "$root/events" && [ ! -f "$root/vm" ] || fail "$mode target not rejected safely"
done
run collision
[ -f "$root/vm" ] || fail 'lost unowned clone'
if grep -Eq '^(delete|stop)$' "$root/events"; then fail 'touched unowned clone'; fi
grep -Fq "$(cat "$root/vm")" "$root/result" || fail 'unresolved clone not named'
rm "$root/vm" "$root/spare/active"
run unfinished
if grep -qx steps.tsv "$root/events"; then fail 'retrieved unfinished output'; fi
run failure
[ "$(grep -E '^(received|steps.tsv|stop|delete|list)$' "$root/events" | tail -5)" = 'received
steps.tsv
stop
delete
list' ] || fail 'guest failure did not collect before verified cleanup'
grep -qx 'safe steps.tsv' "$root"/out/*/steps.tsv || fail 'safe record lost'
run success
grep -qx isolated-launch "$root/events" || fail 'guest launch was not isolated'
printf changed > "$root/candidate/setup.sh"
run changed
[ ! -s "$root/events" ] || fail 'accepted changed setup'
printf abc > "$root/candidate/setup.sh"
run denied
[ "$(tail -1 "$root/events")" = list ] || fail 'failed deletion not checked against inventory'
rm "$root/vm" "$root/spare/active"
run retained
grep -Fq "$(cat "$root/vm")" "$root/result" || fail 'retained clone not named'
rm "$root/vm"
run blocked
if grep -qx clone "$root/events"; then fail 'started another story after incomplete cleanup'; fi
echo 'lifecycle passed'

# walk: a new person's setup, played on a fresh machine (NOT an action)

`walk/` is shared tooling, not a composite action: it has no `action.yml` and
is never a `uses:` target. Callers run it through the reusable workflow
[`.github/workflows/walk.yml`](../.github/workflows/walk.yml), pinned to a
tools-actions release; that workflow checks out `walk/` at the same commit.

## What a walk is

A walk plays one person setting up the subaud tools on one of GitHub's fresh
machines, from the setup line the site gives to the moment the agent's
session opens, and keeps a video of the terminal and of each tool's page. It
signs in as the walks' test account, never a person's. It stops when the
agent's session opens: a GitHub machine has no agent sign-in.

Each person is one script, built from the steps in `lib.sh`:

| Person | Script | Systems | Prepared before the line | Their own checks, straight after the line |
|---|---|---|---|---|
| New to kempt | `new-to-kempt.sh` | macos, ubuntu | nothing | none |
| Already on kempt | `already-on-kempt.sh` | macos, ubuntu | `follow_starter`: kempt follows the starter at its previous release | `check_followed` |
| Keeping their own setup | `own-setup.sh` | macos, ubuntu | `follow_own_repo`: kempt follows their own repo (`fixtures/own-setup/`), and they edited their rules file | `check_own_setup` |
| Updating from an older install | `updating.sh` | macos, ubuntu | `install_previous`: kempt follows the starter with every core tool at an earlier release (the walk's `from`, else each one's release before latest) | `check_updated`, `upgrade_held` |
| Linux standing in for WSL | `wsl-stand-in.sh` | ubuntu-container | nothing (`check_clean_path` first) | `check_service_skipped`, `check_addresses` |

Each person's own checks come straight after the line, before `check_kempt`,
`check_tools`, `check_session` and `open_pages`, so a red in the shared steps
never hides whether that person's own part worked. The preparation runs
inside the terminal recording, so the video shows what the person had
before the line.

## The steps

Each step prints one line saying what it checked, and records it in
`steps.tsv`. A failed step prints what failed and stops the walk with the
step's name.

| Step | What it checks |
|---|---|
| `stock_machine` | Makes the runner look like a person's machine where GitHub's image differs in a way a person would see. Ubuntu: `new-to-kempt` requires and keeps the runner's readable `~/.bash_profile`. Other Linux walks set it aside in the runner's home and require no readable `~/.bash_login` so Bash reads `~/.profile`. The evidence records the choice, not the profile contents. macOS: the runner is allowed to control Google Chrome by AppleScript (TCC), standing in for the person clicking OK when macOS asks, since cast opens its window that way; Chrome's quarantine mark is cleared, standing in for the person clicking Open when Gatekeeper asks about an app downloaded from the Internet (the image installs Chrome with Homebrew); and Chrome's `First Run` file is written, standing in for the person clicking Start on Chrome's first-run dialog. Either dialog holds cast's AppleScript until it times out. Runs before the recording. |
| `prepare_token` | `$SUBAUD_TOKEN` is written to `~/.config/subaud/token` (mode 600), where setup.sh's connect step looks before it asks for a key, then unset, so the tools read the file as a person's do. Runs before the recording. |
| `run_setup_line` | The line a person pastes, `curl -fsSL https://subaud.tools/setup.sh \| sh -s --`, runs to the end. With a pull request's own setup line (`WALK_SETUP_FILE`), that file runs in place of the fetched one and is the evidence's `setup.sh`. The script is fetched live once into the evidence folder (a failed fetch fails the step, which a pipe into `sh` could hide), and that saved copy is what runs, read by `sh -s --` as from the pipe. Its output goes straight to the terminal, as a person's does. When it fails, the FAILED line comes straight after the line's own output and quotes its last line, read back from `terminal.cast` (asciinema writes it as it goes; escapes and carriage-return redraws removed): `the setup line failed with exit N: subaud setup: …` for an error of setup.sh's own, or `the setup line stopped with exit N and no message; its last line was: …` when it printed none. The walk's own checks (`after-setup.txt`) follow under the heading `==> the walk's own checks after the failure:`. |
| `put_build` | Only with a pull request's build (`WALK_BUILD`, walk.yml's `build`). Inside `run_setup_line`: before the line, kempt's build alone (the line runs kempt); after it, every tool's, kempt's again (the line's kempt apply replaces kempt with its release). The tools are the caller's (`WALK_BUILD_TOOLS`, walk.yml's `tools`): each `<tool>_<os>_<arch>.tar.gz` for this machine (`darwin_arm64`, `linux_amd64`) is unpacked and its binary put at `~/.local/bin/<tool>`; its `version` before and after go in `build.tsv` and the step's one line, `<tool>: <before> -> <after>` for each. Each build's version line must carry the caller's commit (`WALK_BUILD_COMMIT`) and a version the access service lists as a release of the tool. After the line, everything the line left running from a replaced binary is restarted with the build: a page server a launchd or systemd user service runs (its program is the tool) by restarting that service, never `serve --stop` (cast's login service waits on a serve `cast window` started and takes over when it stops, so `serve --stop` would find a server still there); a serve outside the service, still on the release once the service is restarted, is then stopped with `serve --stop`, whatever it says. A page server no service runs is stopped with `<tool> serve --stop`, so the next start is the build's. Then the process in each such tool's live `serve.json` must run the build at `~/.local/bin/<tool>` (the same file, by inode) within `WALK_SERVE_WAIT` seconds (30), and a service-run page must be served again, or the step fails naming the tool and the binary its page server runs. Also restarted: a launchd or systemd user service whose program is the tool (`launchctl kickstart -k`, `systemctl --user restart`), and the person's session, opened again as setup.sh's `open_session` opens it (its tmux server stopped, then `cast new subaud-start/start --agent claude --no-sidebar --json --command <claude> "Get me started with subaud."` and `cast window`) when cast is replaced or a process of the release outlives the rest (the agent's channels); a process of the release still running after that fails the step, naming it. With kempt's build, the line's kempt commands are watched (`kempt_watch`: each kempt process under the line, by the inode of the binary it runs); the line's setup commands (`kempt init`, `update`, `layer`, `adopt`, `apply`) each go in `build.tsv` as `kempt line-ran <arguments> build|release`, and one that ran the release fails the step (as does seeing none). Any other kempt seen under the line is a read-only probe (`kempt version`, `kempt doctor`, a session's status calls): it goes in `build.tsv` as `kempt probe <arguments> build|release` for the evidence, and never fails the step, since one started after the line's apply put kempt's release back runs the release by design. A named tool with no tarball for this machine, a tarball without its binary, a build without the commit or a released version, or a binary that doesn't run (with what `codesign -v` says on a Mac) fails the step, naming it. A quarantine mark, which a local build never has, is cleared and the line says so. |
| `follow_starter_ref` | Except for `own-setup`, only with `WALK_STARTER_REF` (walk.yml's `starter_ref`), first in `run_setup_line`. A machine with no git (the WSL stand-in's container; stock WSL Ubuntu ships it) gets it first, as setup.sh installs it on Linux (`apt-get update` and `apt-get install -y git`, with `sudo -n` when not root), with a line saying so; git that can't be installed fails the step. kempt follows the starter's branch as `follow_starter` follows its previous release: the checkout (still on main) is `git reset --hard` to the branch's head, and the line's `kempt update` (`git pull --rebase`) puts main under it, which is what merging it makes. Someone whose kempt follows nothing yet gets kempt (the build's, when the build holds kempt; else kempt's installer) and `kempt init` with the starter first, so their line takes `kempt update`; an unexpected base fails the step. |
| `prepare_starter_layer` | For `own-setup` with `starter_ref`, fetch the branch as `main` in a temporary bare Git repo outside the evidence and check it against the pull request head (`WALK_STARTER_COMMIT`). Only the setup process gets Git’s `url.<local-url>.insteadOf` for the starter URL, in its system config, where it comes before the rule kempt keeps in the clone. The line still adds the layer for the first time, with its usual URL. |
| `follow_starter` | Already on kempt, and (with a time) Updating. kempt's installer (`curl -fsSL https://kempt.subaud.tools/install.sh \| sh`, gated, so after `prepare_token`), then the starter cloned into kempt's repo dir (`git clone https://github.com/subaud-tools/starter.git ~/.config/kempt/repo`, as `kempt init` clones it), put with `git reset --hard` at its previous release, and `kempt init -yes -profile suite https://github.com/subaud-tools/starter.git`, which applies that commit and never main: someone on an older kempt had the starter of that time, and that kempt may not apply today's main. `kempt init` fast-forwards a checkout it reuses to its upstream, so for the init alone the branch's upstream is itself (`branch.main.remote .`), then `origin` again for the line's `kempt update`. The starter has no release tags, so its previous release (`previous_starter`) is the second line of `git log -2 --format=%H -- kempt.toml` in that clone. For Updating, `starter_when` gives the time instead: the publish time of kempt's previous release, which is the `Last-Modified` of its receipt for this machine's tarball (`kempt/<version>/kempt_<os>_<arch>.tar.gz.receipt`, fetched through `POST /links`; the receipt itself holds no time). The commit is then `git rev-list -1 --first-parent --before=<time>` on main. When the download has no `Last-Modified`, it falls back to the day `kempt version` names and takes the newest commit before that day, with a line saying so. |
| `check_followed` | The line printed "Checking the suite…" (setup.sh's `kempt update` branch, not `kempt init`), kempt's `state.json` still names the starter as its base with no `subaud` layer, and the checkout is at `origin/main`'s head; following a starter branch, `origin/main`'s head with every commit of the branch on it (`git cherry`). |
| `install_previous` | Updating from an older install. For each core tool (kempt, muster, galley, cast, scratch, creel, diazo, billet) the access service's `GET /versions/<tool>` lists its fully signed releases, oldest first, and `/dl/<tool>/latest` names its latest (read as kempt's installer reads it, through `POST /links`), both asked with the token `prepare_token` wrote, from a curl config that never reaches a command line or the evidence. The release each starts from is the one the walk's `from` input (`WALK_FROM`, `tool=version` pairs) names, which must be listed and not the latest; any tool left out starts from the release just before latest; a tool with only one listed release fails the step. They are kept in `previous.tsv` (tool, from, latest). Then kempt's installer with `KEMPT_VERSION` at kempt's, `follow_starter` with the starter as it stood when that kempt release was published (the newest commit on its main no later than then: someone on that kempt had that starter, and an older kempt may not apply today's main), and `version = "X.Y.Z"` written under each core tool's download step in the starter's checkout, `kempt apply -yes` (with `setup = true` it takes that release's setup too), and the checkout put back with `git checkout -- kempt.toml`. Each tool must then report the release it was pinned to. The line's `kempt update` brings them up to date, new major releases held (`check_updated`). What an older setup.sh left besides kempt and the tools (its PATH lines, `~/subaud-start`) isn't made. |
| `check_updated` | Each core tool's `<tool> version` now names a release other than the one `install_previous` installed, and it is the release `/dl/<tool>/latest` names; for a tool of a pull request's build, the version the line left, before `put_build` replaced it. One exception: `kempt update`, all the line runs on a machine set up before, takes kempt itself to any release but holds every other tool at a new major one (0.x to 1.0). Such a tool must still be at its earlier release, and the line must have printed kempt's own words for it, `held <tool> <from> -> <to> (major release): run kempt upgrade <tool>` or, from a kempt that prints plain words, `<tool> <from> → <to> a new major version` with `To take it: kempt upgrade <tool>` on the next line, naming its latest release; it goes in `held.tsv`. A tool that went to a new major release without `kempt upgrade` fails. Every tool is checked; a failure names each that didn't move and wasn't named as held, or moved but not to latest. |
| `upgrade_held` | Only when `check_updated` found a tool held. `kempt upgrade -yes <tool>` runs for each, the command the line named, and the tool must then report the release it was held from (or a later listed one). A tool of a pull request's build isn't upgraded, since `put_build` already replaced it; the step says so. |
| `follow_own_repo` | Keeping their own setup. `fixtures/own-setup/` (their kempt repo: profile `mine`, linking `config/own/aliases` to `~/.config/own/aliases` and `claude/CLAUDE.md` to `~/.claude/CLAUDE.md`) is copied outside the home (`$WALK_OWN_REPO`, default `$TMPDIR/walk-own-kempt`) and made a git repo with one commit, standing in for their GitHub repo; Claude Code's installer (someone keeping their Claude Code rules has it, and kempt links nothing into `~/.claude` without it); kempt's installer and `kempt init -yes -profile mine <that repo>`; then they append `- my own rule, added by hand` to `~/.claude/CLAUDE.md`, through the link into their checkout. setup.sh then takes its `kempt layer add -under subaud` branch. |
| `check_own_setup` | kempt's state still names their repo as the base, with the starter as the layer `subaud`; `~/.config/own/aliases` and `~/.claude/CLAUDE.md` are still links into their checkout holding every line of the fixture's file; and their own line is still in `~/.claude/CLAUDE.md`. A failure names the file. With `starter_ref`, the `subaud` layer’s `source.dir` checkout must match the pull request head. `steps.tsv` records expected and actual commits before and after setup. |
| `check_addresses` | WSL stand-in. Each tool with a page, started as `<tool> serve` with no `--no-open` (there is no xdg-open), prints a `http://127.0.0.1:<port>` address within 30 seconds (its own, or the running server's, as "is running: <addr>") and a server answers there. Every tool's serve is run, even one already serving; the step fails naming each that printed no usable address, with what it printed. |
| `check_clean_path` | WSL stand-in, before the line. The person's shell finds none of the walk's own tools (node, asciinema, agg). |
| `check_service_skipped` | WSL stand-in. `kempt plan` names every service step it can't set up with kempt's reason, `(skipped: …)` or a backend's `(… requires …)`; any other service line (a failure, a change) fails the step (with no systemd, "(systemd backend requires systemctl)"; one declared for another system, such as cast's `only = darwin`, "(skipped: os != darwin)"); with none declared for the machine, the step says so and passes. Its output is kept in `kempt-plan.txt`. |
| `check_kempt` | `kempt doctor` reports nothing wrong. |
| `check_tools` | Each core tool (kempt, cast, diazo, galley, muster, creel, billet) runs `<tool> version`, `<tool> login` says the machine is signed in (it exits 0 only when the machine keeps a token), and a new terminal's login shell finds it on PATH. The walk skips `login` for cast and creel. Older versions open a picker or popup instead. Their current routing is checked with fake handlers in tackle, not by signing in during this walk. A tool command still running after 60 seconds is stopped and fails the step. |
| `check_session` | `cast list --json` lists `subaud-start/start`, `claude` is running under one of the session's panes (it gets 30 seconds to start), and that process's arguments carry "Get me started with subaud." (its pane is read only when the arguments can't be; the line says which). On Linux the printed `tmux -L '<label>' attach -t '<name>'` in `setup-out.txt` must match that session in `cast-list.json`. The walk compares text, never runs the printed command. The pane capture, the process list and the agent's process line are kept. |
| `open_pages` | Each tool with a page (kempt, cast, diazo, galley, muster, billet) starts it with `<tool> serve --no-open`, and `pages.mjs` opens it in headless Chrome (`--use-mock-keychain --password-store=basic`): it answers, shows something, and is recorded at 1280 by 720 with a screenshot. A request of the page that its own server refuses (4xx or 5xx) fails the step, naming the tool and the request, since the person sees that page broken. Every page is opened and recorded before the step fails. creel has no page. |

What the walk can't see on GitHub's machines: their images already have
Homebrew, Google Chrome, node and git, and passwordless sudo. So a walk never
runs setup.sh's Homebrew or Chrome installs and never meets a sudo password
prompt (on Ubuntu, apt runs through `sudo -n`). A Mac straight out of the box
is covered by the virtual Mac walks (PART4), not here.

## The WSL stand-in (`ubuntu-container`)

On the `ubuntu-26.04` runner the workflow starts `ubuntu:26.04`, pinned by
its index digest, with `docker run -d --init --network host`. It adds only
what a stock WSL Ubuntu has that the image lacks: `curl`, `ca-certificates`,
`sudo`, a user `person` with the runner's uid and passwordless sudo (the
other walks meet no sudo password either), and the locale WSL's logins get,
`LANG=C.UTF-8` (`/etc/default/locale`, and on the walk's `docker exec`,
which makes no login). There is no systemd and no
xdg-open. The person's home is the runner's `$RUNNER_TEMP/walk-home`; the
walk's scripts and the recorders are mounted read-only at their runner
paths, the evidence folder read-write. node and asciinema, which the walk
itself needs, come from the recorders folder and are named only on the
walk's own commands (`WALK_NODE`, `WALK_ASCIINEMA`): the setup line and the
person's checks run with the person's own PATH, and `check_clean_path`
checks that it finds neither before the line. The walk runs inside with
`docker exec -u person`. The pages are opened as a WSL person opens them,
from a browser outside: `sh walk/wsl-stand-in.sh pages` runs on the runner
while the container is up, with `XDG_STATE_HOME` in the mounted home, and
records `open_pages` into the same `steps.tsv` through the shared network.
`collect` runs on the runner as for the other systems.

What it can't see: a real WSL machine's sudo password, its Windows browser
and `/mnt/c`.

What the checks can't see: `login` says the machine keeps a token, not that
the access service still takes it; the setup line's connect step is what
asks the service (it prints "Already connected"). Pages are checked to open
and show their first screen, not for what that screen says.

## The evidence

Everything goes in `$WALK_EVIDENCE`, which the workflow uploads as the
artifact `walk-<person>-<system>`, kept 30 days:

- `terminal.mp4`: the whole walk's terminal (pauses over 5 seconds are
  shortened); `terminal.cast` (asciinema) and `terminal.txt` beside it.
- `pages/<tool>.mp4` and `pages/<tool>.png`, `pages/<tool>.log` (page errors and refused requests), `pages/<tool>.txt` (the text the page showed),
  `pages/pages.json`, and each page server's log.
- `steps.tsv`, `summary.md`, `setup.sh` (the script the line ran), `build.tsv` (a pull request's build: tool, before-line or after-line, the version before, the build's), `previous.tsv` (the updating person's releases: tool, from, latest), `held.tsv` (the tools the line held at a new major release: tool, from, to), `setup-out.txt` (what the line printed, read back from `terminal.cast`), `kempt-install.sh` (kempt's installer, for the people already on kempt), `kempt-plan.txt` (the WSL stand-in),
  `kempt-doctor.txt`, `tools.txt`, `cast-list.json`, `session-pane.txt`, `agent-process.txt`,
  `processes.txt`.

The summary, also on the run's page, lists each step's line, and for a failed
walk the step and the time in `terminal.mp4` where it failed. `collect`
checks every recording and log for the token before it makes any video: a
recording that holds it is deleted with everything made from it, no video is
made of it, and the job fails.

## How a repo calls it

```yaml
jobs:
  walk:
    uses: subaud-tools/tools-actions/.github/workflows/walk.yml@vX.Y.Z
    with:
      person: new-to-kempt
      systems: '["macos","ubuntu"]'
    secrets:
      SUBAUD_TOKEN: ${{ secrets.SUBAUD_TOKEN }}
```

Pin an exact release tag, never a branch. The artifact is named
`walk-<person>-<system>`, with `-build` on the end when `build` is given. `person` is one of the scripts
above: `new-to-kempt`, `already-on-kempt`, `own-setup`, `updating` or `wsl-stand-in`.
`from` (updating only) names the releases the person updates from, as
`tool=version` pairs (`muster=0.48.1 galley=0.30.0`), each one the access
service lists; any core tool left out starts from its release before latest.
Left empty, every core tool starts from its release before latest.
A pull request walks its own change with three more inputs, each empty by
default (what is live):

- `build`: the name of an artifact an earlier job of the calling run uploaded
  (the walk's job `needs` it), holding `<tool>_<os>_<arch>.tar.gz` for each
  tool, as go-release packages them: the tool's binary, named for it, at the
  tarball's top. `darwin_arm64` for `macos`, `linux_amd64` for `ubuntu` and
  `ubuntu-container`. See `put_build` and [A pull request's build](#a-pull-requests-build).
- `tools`: with `build`, the tools the caller built, space-separated
  (`kempt muster`). Each must have a tarball for every system walked.
- `commit`: with `build`, the commit it was built from; each tool's version
  line must carry it. Empty: the pull request's head commit, else the run's.
- `setup_line`: a path in the calling repo (`sites/subaud.tools/setup.sh`).
  The walk checks out the calling repo at the run's commit and runs that file
  in place of `https://subaud.tools/setup.sh`.
- `starter_ref`: a branch of the starter for kempt to follow
  (`follow_starter_ref`). For `own-setup` on a starter pull request, pass
  `${{ github.head_ref }}` to test the proposed layer (`prepare_starter_layer`)
  without replacing the personal base. Omit it to use the live starter.

```yaml
jobs:
  build:
    runs-on: ubuntu-26.04
    steps:
      # ... build <tool>_darwin_arm64.tar.gz and <tool>_linux_amd64.tar.gz
      - uses: actions/upload-artifact@<sha> # vX.Y.Z
        with:
          name: pr-build
          path: dist/*.tar.gz
  walk:
    needs: build
    uses: subaud-tools/tools-actions/.github/workflows/walk.yml@vX.Y.Z
    with:
      person: new-to-kempt
      build: pr-build
      tools: muster
    secrets:
      SUBAUD_TOKEN: ${{ secrets.SUBAUD_TOKEN }}
```

`systems` is a JSON list of `macos` (the `macos-26` runner), `ubuntu`
(`ubuntu-26.04`) and `ubuntu-container` (the WSL stand-in, on
`ubuntu-26.04`); each person's systems are in the table above. One job runs
per system, and the Mac minutes are billed to the calling repo (free in a
public one). A pull request from a fork gets no secret: each job then passes
with its steps skipped and a note in the run's summary, so a required walk
check doesn't fail a fork's pull request. (The skip is inside the job, not a
job-level `if`: a matrix job skipped at the job level posts no check under
its system's name, and a required check would wait forever.) Dependabot's
pull requests walk when the repo has `SUBAUD_TOKEN` as a Dependabot secret
too.

`mac_runner` is the label of a self-hosted Mac to run the `macos` walks on in
place of `macos-26`, for a private repo that would pay for GitHub's. Each job
needs a fresh machine, such as a Tart copy deleted after the job, with what
GitHub's image has and the walk relies on: Homebrew, node, git, Google Chrome,
passwordless sudo, and the program that starts the runner allowed to control
Chrome (`stock_machine` allows only GitHub's own agent).

Call the walk from a `pull_request` workflow, never `pull_request_target`: a
walk runs the pull request's build and setup line, and `pull_request_target`
would run a fork's code with the base repo's secrets.

## A pull request's build

kempt installs only signed releases, so a build is put in place after the
line, and the checks and pages after it run the build. What that means:

- **Its version: callers must stamp it.** Stamp each binary as go-release
  does, `<tool> <version> (<commit>, <date>)`, with the tool's latest
  release's version and the pull request's head commit (go-release's
  ldflags, with `{version}` the latest release's). kempt's setup step looks
  for the release by the version the binary reports: one above every release
  looks for a release that doesn't exist and fails; and kempt's own build
  reporting an older version (or none, `dev`) is self-updated away by the
  line's `kempt update`, which then runs the release. `put_build` fails a
  build whose version isn't one the access service lists, saying so, and one
  whose version line doesn't carry the commit.
- **On a Mac.** `go build` signs a darwin/arm64 binary ad hoc (`codesign -dv`
  says `adhoc,linker-signed`), and macOS runs it: download-artifact and tar
  leave no quarantine mark, and only a marked binary is killed by Gatekeeper
  (exit 137). kempt checks the family's Developer ID only on what it
  downloads, never on the binary in place.
- **kempt afterwards.** `kempt doctor` (`check_kempt`) sees each build as a
  pending change, "replace a local build of <tool>", which it reports as
  info, not a finding, so it passes. `kempt apply` or `kempt update` would put
  the release back; the walk runs neither after `put_build`.
- **kempt's own build** goes in before the line, and the walk checks that it
  ran the line. kempt has no way to keep a local build: its download step for
  kempt compares the binary's bytes with the release's and replaces a build
  that reports the release's own version ("replace a local build of kempt").
  The kempt process doing that is the build and carries on as the build, so
  the line's kempt command (init, update or layer add; the walk's agent is
  Claude Code, so there is no `kempt adopt` or later `kempt apply`) runs the
  build to its end, as `build.tsv`'s `line-ran` rows show. A kempt command
  the line starts after that runs the release, and so does kempt update's
  self-update when the build reports an older version: either fails
  `put_build`. setup.sh runs kempt's installer again for someone keeping
  their own setup; while the build runs the line, that installer installs
  into `$WALK_KEMPT_ASIDE`, so the build is the kempt that adds the layer.
  After the line the build goes in again.

## Running it

The walks run only on GitHub's throwaway runners: the setup line installs
Homebrew packages, Claude Code and the tools into the machine's home. Don't
run a walk on your own machine.

```sh
WALK_EVIDENCE=<dir> SUBAUD_TOKEN=<token> sh walk/new-to-kempt.sh   # the walk
WALK_EVIDENCE=<dir> sh walk/new-to-kempt.sh collect                # videos and summary
```

Each person runs the same way (`already-on-kempt.sh`, `own-setup.sh`,
`updating.sh`, with `WALK_FROM` for its from). The
WSL stand-in runs inside its container, then `pages` on the runner, as the
workflow does.

The walk needs asciinema 3, node and playwright-core (`WALK_PLAYWRIGHT`, its
`index.mjs`); `collect` needs agg and ffmpeg. The workflow installs ffmpeg
after the walk, so the machine is as GitHub made it while the line runs.

`bash walk/tests/handoff.sh` uses only saved text, JSON and fixture paths. It
checks that a missing instruction, wrong socket flag, label or target fails,
and that the two profile cases keep profile contents out of the evidence.
Setup's own fixtures check preservation of personal lines and a single PATH
block after two applications. Neither fixture proves a clean login. For each
changed revision record the isolated run ID and non-skipped steps: look for
both `stock_machine` choices, `check_tools` finding the tools in a new login,
`check_session` matching the Linux instruction, and the muster HTTP response.
The prepared Mac runner cannot prove delayed approval. Sign-off also needs a
fresh isolated desktop recording showing Chrome's question held through the
timeout, approval, Return and the same session opening.

`tests/test.sh` checks the steps and the reporting with fake tools and a
throwaway HOME; CI runs it. The walk itself is proven by
`.github/workflows/walk-self-test.yml`, which walks every person on each of
their systems on any pull request that changes `walk/` or `walk.yml`, and
new-to-kempt with a build of kempt, muster and cast. The core tools' repos are
private, so that build is a stand-in made in the same run: their latest
releases repacked with the commit stamp changed to the pull request's, the
darwin binaries signed ad hoc as go build signs them.

## Private release walk on a designated Mac

`desktop/run.sh` is a host controller, not a GitHub action. It is **not ready
for live use** until the guest adapter and signed helper are installed and
separately verified. The offline check is `sh walk/desktop/tests.sh lifecycle`.
It uses a private fixture, a synthetic guest payload and a PATH containing
only Python and fake Tart, SSH and machine identity commands.

### One-time preparation (requires separate approval)

1. Have the owner designate an Apple silicon Mac as a VM host only. Get
   approval for preparation, then separate approval before a live walk.
   Check supported macOS, Python 3.9+ and storage for a stopped base, one
   clone and private video. Install Tart only on the approved host. Check `tart list --format json` supplies
   Source, Name and State and `tart run` supports `--no-graphics --no-clipboard`.
   Use a trusted PATH and a single local Tart store. No other VM may run or
   be managed concurrently; never share this image or its SSH host key.
   Stop if isolation is unavailable. Never run setup, send desktop input or
   capture the host display. Disable clipboard sharing and folder mounts.
   Each walk runs inside a fresh disposable guest, never a host user account.
2. Prepare a clean local macOS image with a disposable `walk` login, a
   logged-in desktop and restricted SSH for a dedicated walk-only key.
   No personal accounts, suite, Homebrew, product prompt approvals, shared
   folders or forwarded credentials. Grant accessibility and capture only
   to the signed guest helper. Its `/usr/local/libexec/walk-guest probe`
   must report exactly `<marker> ready` on one line only after checking the
   image marker and active login display. Make the marker unique to this
   image. Pin its Ed25519 public host key out of band. Shut down the image.
3. Outside git, make one owner-only directory (mode 700) for this host.
   Set `WALK_SPARE` to its absolute path. Keep the dedicated SSH client key
   in `identity` (mode 600, no agent) and write `spare.json` with string
   fields `uuid` (the designated host's IOPlatformUUID), `base` (simple
   local image name), `marker` (letters, digits, `_` or `-`) and `host_key`
   (`ssh-ed25519` plus a space and the public key, no comment). Do not
   derive these pins from the target at run time.

### Candidate and ownership

Use a trusted candidate directory with `setup.sh`, `<tool>_darwin_arm64.tar.gz`
and `pins.json`. Its five string fields are `tool` (lowercase tool name),
`revision` and `starter` (full lowercase 40-hex commits), `build` and `setup`
(lowercase SHA-256 of the archive and setup script respectively). Use an
existing private output directory (mode 700) outside git. On the approved
host only, the release-agent interface is:

```sh
sh walk/desktop/run.sh new-to-kempt <candidate-dir> <private-output-dir>
sh walk/desktop/run.sh new-to-kempt-delayed <candidate-dir> <private-output-dir>
```

`new-to-kempt-delayed` is the same story with setup in a visible Terminal
window and Chrome's first prompt held; see
[Delayed Chrome approval](#delayed-chrome-approval).

The controller checks the host and stopped inventory, acquires exclusive
ownership via `WALK_SPARE/active`, and boots a uniquely named clone. It
allows three minutes for guest discovery and readiness and 30 minutes for
the story. Only after pinned SSH, marker, display and sole-running-clone
checks does it send `lib.sh`, `guest.sh` and the three candidate files to a
new private guest directory. `sh guest.sh <story> <marker>` runs there, never
on the host. The guest must publish only safe, immutable files under
`finalized/`, writing `READY` last. Even on failure the host requests only
`steps.tsv`, `identity.json` and `video.mp4` after that marker. Missing files
cannot pass. Keep evidence private; withhold uncertain media, remove any
exposed evidence and have the owner revoke exposed access.

Only a successful clone grants permission to stop and delete that name.
The controller checks inventory again after deletion. An unresolved clone
blocks subsequent walks: inspect the reported name and `active` record on
the host with the owner. After an interruption or collision never assume
a VM belongs to this walk. Confirm ownership before any manual removal,
verify absence and the stopped base, then clear the stale `active` record.
A lifecycle check alone is not desktop or release proof.

### New-user guest contract (unverified until the isolated guest review)

Prepare these **only in the separately approved image**, never on the host:

- On macOS 14 or newer, build `desktop/Guest.swift` from the reviewed revision
  without `SYNTHETIC`. Sign it, verify its signature and install it read-only
  as `/usr/local/libexec/walk-guest`. Register a one-shot Aqua LaunchAgent
  `tools.subaud.walk-guest` for `walk`, with that executable and `serve` as
  its arguments, no KeepAlive. Grant only that helper Accessibility and Screen
  Recording. Create `~/.walk-control` empty, mode 700. SSH `probe` and `submit`
  kickstart this agent in `gui/<uid>` and wait for a unique response; only the
  agent checks the console, drives windows and runs the scenario. Verify these
  prerequisites again if the binary, login session or image changes.
- Put Node and asciinema 3 under `/usr/local/libexec/walk-tools/` as `node`
  and `asciinema`, outside the person's PATH. Provide the guest's own
  approved test machine entitlement through a restricted guest-only file
  `/usr/local/etc/walk/entitlement`, provisioned separately from the payload.
  Missing or empty access stops before setup. Never provide a provider login.
- Under `/usr/local/etc/walk/` keep a read-only `marker` matching the host's
  pin and a read-only `expectations.json` prepared independently of the run.
  Both must be protected from changes by the walk login. No default routes,
  first-use discovery or accepting the URL that appeared. Missing or invalid
  expectations block before setup. Never put private values in this repo.

Have the owner verify the following JSON fields against the **specific**
provider's published sign-in contract, the reviewed Cast/session routing
source and trusted, non-sensitive UI references for the installed versions.
Record the sources and revisions privately with the image. If a route,
window, prompt or safe area cannot be verified independently, do not run.

| Field | Required evidence |
| --- | --- |
| `routes.provider` | Exact HTTPS origin and encoded path of the visible handoff. No user info, query or fragment. An installer URL is not sign-in evidence. |
| `routes.page` | Exact loopback scheme, host, port and path for the intended session page. The loaded front browser web area must also show the exact static session label `subaud-start/start`. A dynamic route that cannot be pinned ahead of time blocks the walk. |
| `browser`, `terminalTitle` | Browser bundle ID and exact Ghostty window title containing `subaud-start/start`. The terminal must expose its text through Accessibility. |
| `dialogs` | Every expected first-launch dialog, as `{bundle,title,button,view}`, with an optional `hold`. Require an exact match and the approved prompt in view before pressing its button. Never approve authentication, private input or permission bypasses. |
| `dialogs[].hold` | Delayed story only: seconds (more than 0, at most 600) the dialog stays unpressed waiting for setup's Return line in Terminal; the same bound then applies to pressing Return. A dialog without it is pressed as soon as its frames are proven. A hold in the other story's policy blocks it. |
| `setupTerminal` | Delayed story only, required there: `{title,view}` of the Terminal window (`com.apple.Terminal`) running setup, at the moment its last line is setup's Return line. The helper titles the window `subaud setup`; record the exact title Terminal shows on the image. |
| `returns`, `promptViews`, `agentPrompt` | Ordered exact terminal lines where Return is approved, a corresponding view for each, then the exact agent line where Return opens sign-in. Use empty arrays for no preliminary Returns. No input or capture after this transition. |
| `terminalOpening`, `pageOpening` | Each `{title,view}` describes the opening window **before** the settled session. The browser must already identify the pinned session URL while loading. Missing this interval blocks proof. |
| `terminalView`, `pageView` | Approved views of the settled agent prompt and the loaded session page respectively. |

A view has `x`, `y`, `width`, `height` in window points and `hashes`, a
nonempty list of independently approved lowercase SHA-256 digests of the
ScreenCaptureKit image provider bytes at that size and rendering configuration.
Review every variant outside the walk. Each digest belongs to only one scene.
The rectangle must show the window context and relevant prompt or session,
cover at least 75% of window width and 50% of height, and exclude browser
chrome, private fields and credentials. If that's impossible, stop. Never
learn safe pixels from a candidate.

After test entitlement preparation, the helper checks the front window on
each polling tick (90 ms plus processing). It acquires a fresh window-filtered
frame during approved intervals, checks its digest before encoding and places
it at its guest position on a black canvas the size of the guest display.
No other desktop pixels enter the movie. Timestamps are elapsed capture times,
not artificial holds. Black intervals and `gap` rows mark suspended capture.
Each opening needs at least two frames over 80 ms before its settled window;
each settled window and expected prompt needs at least four consecutive frames
over 450 ms, with no gap over 500 ms. The prompt must precede its action.
Unknown pixels stop the walk. On failure a finalized safe prefix, when
available, accompanies the incomplete step record; it cannot prove success.

`steps.tsv` is elapsed milliseconds, step and outcome. `identity.json` holds
the checked pins, numeric tool versions and “Sign-in reached, completion not
tested.” `video.mp4` is published only after the encoder finishes. The private
terminal cast, setup output and raw diagnostics stay in the disposable clone.
The shared setup path checks the running build; the guest also compares the
installed binary with the pinned archive, hashes the executed setup copy and
checks the final starter checkout without pre-installing a starter.

### Delayed Chrome approval

`new-to-kempt-delayed` records what a new person sees when they don't answer
Chrome's automation prompt in time: cast's window request times out (-1712),
setup prints `Finish Chrome's prompts, then press Return to open the
session.` and waits, the person approves and presses Return, and the same
`subaud-start/start` session opens in Ghostty with its page.

- The helper writes `setup.command` in the run directory and opens it in
  Terminal, so setup has a real terminal. It runs `guest.sh record-delayed`
  with an environment built from nothing; asciinema records without
  `--headless`, so Terminal's keys reach setup's read from `/dev/tty`, and
  `WALK_PERSON` and `CI` are left out of setup's own environment (the walk
  keeps them). `setup-out.txt`, the shared checks and the versions are
  collected as for `new-to-kempt`. The other story keeps the hidden terminal.
- Prepare a separate `expectations.json` for this story: Chrome's prompt
  with a `hold`, and `setupTerminal`. The helper refuses it for
  `new-to-kempt`, and refuses a policy without a hold for this story.
- A held dialog stays unpressed until setup's line is the last line of the
  Terminal window's text, read through Accessibility without focusing it.
  Then it is pressed, Terminal is brought forward if needed, and Return is
  pressed only while that window is focused and still ends with the line.
  If the line or the Return doesn't come within `hold`, the story is
  incomplete, never passed.
- `steps.tsv` shows the order: `dialog-<n> held`, `setup-line visible`,
  `dialog-<n> pressed`, `terminal-setup visible`, `terminal-setup pressed`,
  then the Ghostty and page scenes; an expired hold is marked `expired`. The
  frame proof refuses a held press with no line seen, a Return before the
  held press, and a Ghostty opening before the Return.
- After the shared checks, `check_one_session` fails the story unless
  `cast-list.json` holds exactly one session, `subaud-start/start`, and
  `setup-out.txt` shows setup's `Installing the suite…` line once: a second
  session or a reinstall fails it. `new-to-kempt` doesn't run it.

`sh walk/desktop/tests.sh handoff` exercises the decision and the holds only
with synthetic observations and no desktop frameworks; `lifecycle` also checks
that only the delayed story leaves the hidden terminal and that its setup
sees neither walk marker. `sh -n walk/desktop/guest.sh` and
`swiftc -typecheck walk/desktop/Guest.swift` check the guest sources. These
checks establish neither a working UI nor safe live capture.

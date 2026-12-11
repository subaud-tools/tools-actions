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

| Person | Script | Prepared before the line |
|---|---|---|
| New to kempt | `new-to-kempt.sh` | nothing |

## The steps

Each step prints one line saying what it checked, and records it in
`steps.tsv`. A failed step prints what failed and stops the walk with the
step's name.

| Step | What it checks |
|---|---|
| `stock_machine` | Makes the runner look like a person's machine where GitHub's image differs in a way a person would see. Ubuntu: the image's `~/.bash_profile` (stock Ubuntu has none, so login shells read `~/.profile`, where the setup line writes the PATH) is moved into the evidence. macOS: the runner is allowed to control Google Chrome by AppleScript (TCC), standing in for the person clicking OK when macOS asks, since cast opens its window that way; Chrome's quarantine mark is cleared, standing in for the person clicking Open when Gatekeeper asks about an app downloaded from the Internet (the image installs Chrome with Homebrew); and Chrome's `First Run` file is written, standing in for the person clicking Start on Chrome's first-run dialog. Either dialog holds cast's AppleScript until it times out. Runs before the recording. |
| `prepare_token` | `$SUBAUD_TOKEN` is written to `~/.config/subaud/token` (mode 600), where setup.sh's connect step looks before it asks for a key, then unset, so the tools read the file as a person's do. Runs before the recording. |
| `run_setup_line` | The line a person pastes, `curl -fsSL https://subaud.tools/setup.sh \| sh -s --`, runs to the end. The script is fetched live once into the evidence folder (a failed fetch fails the step, which a pipe into `sh` could hide), and that saved copy is what runs, read by `sh -s --` as from the pipe. Its output goes straight to the terminal, as a person's does. When it fails, the FAILED line comes straight after the line's own output and quotes its last line, read back from `terminal.cast` (asciinema writes it as it goes; escapes and carriage-return redraws removed): `the setup line failed with exit N: subaud setup: …` for an error of setup.sh's own, or `the setup line stopped with exit N and no message; its last line was: …` when it printed none. The walk's own checks (`after-setup.txt`) follow under the heading `==> the walk's own checks after the failure:`. |
| `check_kempt` | `kempt doctor` reports nothing wrong. |
| `check_tools` | Each core tool (kempt, cast, diazo, galley, muster, creel, billet) runs `<tool> version`, `<tool> login` says the machine is signed in (it exits 0 only when the machine keeps a token), and a new terminal's login shell finds it on PATH. cast and creel have no `login` command (tackle sends a word it doesn't know to cast's picker and creel's popup), so they are only checked to start; the sign-in is the machine's, which the others report. A tool command still running after 60 seconds is stopped and fails the step. |
| `check_session` | `cast list --json` lists `subaud-start/start`, its pane shows "Get me started with subaud." typed, and `claude` is running under one of the session's panes (it gets 30 seconds to start). The pane capture, the process list and the agent's process line are kept. |
| `open_pages` | Each tool with a page (kempt, cast, diazo, galley, muster, billet) starts it with `<tool> serve --no-open`, and `pages.mjs` opens it in headless Chrome (`--use-mock-keychain --password-store=basic`): it answers, shows something, and is recorded at 1280 by 720 with a screenshot. A request of the page that its own server refuses (4xx or 5xx) fails the step, naming the tool and the request, since the person sees that page broken. Every page is opened and recorded before the step fails. creel has no page. |

What the walk can't see on GitHub's machines: their images already have
Homebrew, Google Chrome, node and git, and passwordless sudo. So a walk never
runs setup.sh's Homebrew or Chrome installs and never meets a sudo password
prompt (on Ubuntu, apt runs through `sudo -n`). A Mac straight out of the box
is covered by the virtual Mac walks (PART4), not here.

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
- `steps.tsv`, `summary.md`, `setup.sh` (the script the line ran), `setup-out.txt` (when the line failed: what it printed, read back from `terminal.cast`),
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

Pin an exact release tag, never a branch. `systems` is a JSON list of
`macos` (the `macos-26` runner) and `ubuntu` (`ubuntu-26.04`); one job runs
per system, and the Mac minutes are billed to the calling repo (free in a
public one). A pull request from a fork gets no secret, so its walk stops at
`prepare_token`.

## Running it

The walks run only on GitHub's throwaway runners: the setup line installs
Homebrew packages, Claude Code and the tools into the machine's home. Don't
run a walk on your own machine.

```sh
WALK_EVIDENCE=<dir> SUBAUD_TOKEN=<token> sh walk/new-to-kempt.sh   # the walk
WALK_EVIDENCE=<dir> sh walk/new-to-kempt.sh collect                # videos and summary
```

The walk needs asciinema 3, node and playwright-core (`WALK_PLAYWRIGHT`, its
`index.mjs`); `collect` needs agg and ffmpeg. The workflow installs ffmpeg
after the walk, so the machine is as GitHub made it while the line runs.

`tests/test.sh` checks the steps and the reporting with fake tools and a
throwaway HOME; CI runs it. The walk itself is proven by
`.github/workflows/walk-self-test.yml`, which runs the new-to-kempt walk on
both systems on any pull request that changes `walk/` or `walk.yml`.

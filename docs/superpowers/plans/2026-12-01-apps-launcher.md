# `apps` launcher Implementation Plan

> The command was later renamed `proxy-hub` (see the design doc). This plan keeps the
> original name.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `apps` command on each host that keeps a registry of web apps and serves a page to open, register, launch and stop them; `proxy-browser HOST` opens it.

**Architecture:** One standard-library Python 3 script, `apps/scripts/files/apps`, deployed by the `scripts` app. Pure functions (registry, `ss` parsing, pid validation) are unit-tested by loading the script as a module; the web server is a `http.server.ThreadingHTTPServer` with a JSON API and one embedded HTML page. `proxy-browser` gains a default URL and an ssh call to `apps serve --background`.

**Tech Stack:** Python 3 (stdlib only), bash, `ss`, `setsid`, `nohup`.

**Spec:** `docs/superpowers/specs/2026-12-01-apps-launcher-design.md`

## Global Constraints

- Python standard library only; no new packages on hosts.
- Server binds `127.0.0.1` only; default port `7000`.
- Registry `~/.config/apps/apps.json` (honour `XDG_CONFIG_HOME`); state `~/.local/state/apps/` (honour `XDG_STATE_HOME`); `<name>.pid` holds `"<pid> <starttime>"`, `<name>.log` the output.
- Mutating requests: `POST`, JSON body, header `X-Apps: 1`, `Host` one of `<short-hostname>.home:<port>`, `localhost:<port>`, `127.0.0.1:<port>`; otherwise 403.
- Launch: `nohup setsid sh -c CMD` in `cwd` (expanded `~`), appending to the log. Stop: TERM to the process group, 5 s, then KILL; only with a valid pid file.
- Script help follows the global script rules (`-h/--help`, every option, defaults, examples, what it changes, errors point at `--help`).

## Review Focus

1. Registering a duplicate name or port, or a port outside 1–65535 → clear error, registry unchanged.
2. Stale pid file (process gone, or pid reused by another process) → app treated as not launched; Stop refuses; Launch works.
3. App whose command exits at once (typo) → shown as down, log shows the error; no "starting" forever.
4. Corrupt or missing `apps.json` → missing is an empty list; corrupt is an error naming the file, never overwritten.
5. `apps serve --background` run twice → second run sees the port in use by `apps` and returns 0 without starting another.

---

### Task 1: Registry and pure helpers

**Files:**
- Create: `apps/scripts/files/apps` (executable)
- Create: `test/apps/apps_test.py`, `test/apps/test-apps.sh`

**Interfaces — produces:**
- `load_registry() -> list[dict]`; `save_registry(apps: list[dict]) -> None` (atomic)
- `add_app(apps, name, port, description="", command="", cwd="") -> list[dict]` raises `AppsError`
- `update_app(apps, old_name, **fields) -> list[dict]`; `remove_app(apps, name) -> list[dict]`
- `parse_ss(text: str) -> list[dict(port:int, pid:int|None, cmd:str)]`
- `read_pidfile(name) -> int|None` (None if missing, dead, or start time differs)
- `port_open(port: int) -> bool`
- `class AppsError(Exception)`

- [ ] Step 1: tests — `test_add_rejects_duplicate_name`, `test_add_rejects_duplicate_port`, `test_add_rejects_bad_port` (0, 70000, "x"), `test_save_load_roundtrip`, `test_missing_registry_is_empty`, `test_corrupt_registry_raises_and_is_kept`, `test_parse_ss` (sample with `127.0.0.1:4779`, `0.0.0.0:8080`, `[::1]:5173`, `*:3000`, and an IPv4 non-loopback `192.168.1.2:22` which is excluded), `test_pidfile_stale_and_reused` (pid of a dead process → None; live pid with wrong start time → None; own pid with right start time → pid).
- [ ] Step 2: run `bash test/apps/test-apps.sh`; expect failures.
- [ ] Step 3: implement. Start time is field 22 of `/proc/<pid>/stat` (parse after the last `)`).
- [ ] Step 4: tests pass. Commit.

### Task 2: Launch, stop, status

**Interfaces — consumes Task 1. Produces:**
- `start_app(app: dict) -> int` (pid) raises `AppsError` if no command, already running, or port in use
- `stop_app(name) -> bool` raises `AppsError` if not launched by apps
- `status() -> dict(apps=[{...app, state: "up"|"starting"|"down", pid, managed: bool, holder: {pid,cmd}|None}], unregistered=[...], ss_available: bool)`

- [ ] Step 1: tests (unittest, temp HOME): `test_start_stop_http_server` (command `python3 -m http.server PORT --bind 127.0.0.1` on a free port: state reaches "up" within 5 s; stop → port closed, pid file gone); `test_stop_kills_children` (command `sh -c 'python3 -m http.server PORT --bind 127.0.0.1; true'` → after stop the port is closed); `test_failing_command_is_down` (command `nonexistent-cmd-xyz` → after 1 s state "down", log mentions it); `test_stop_unmanaged_refused`.
- [ ] Step 2–4: fail, implement (`subprocess.Popen(["nohup","setsid","sh","-c",cmd], cwd, stdout=log, stderr=STDOUT, stdin=DEVNULL, start_new_session=True)`; record pid of the child — with `start_new_session` drop `setsid`'s fork issue by exec'ing `sh` directly so pid == pgid), pass. Commit.

### Task 3: CLI

- [ ] `apps ls|add|rm|start|stop|serve`, `-h/--help` for the top level, help text per Global Constraints including the `/etc/hosts` line and examples. `ls` prints a table plus unregistered ports. Errors: `apps: <message>. Run 'apps --help' for usage.` exit 1/2.
- [ ] Tests: `test_cli_help_exit0`, `test_cli_unknown_command_points_at_help`, `test_cli_add_ls_rm` via subprocess with temp HOME.
- [ ] Commit.

### Task 4: Server and page

**Interfaces — produces HTTP:** `GET /` page; `GET /api/status` → `status()`; `GET /api/log?name=N` → last 200 lines; `POST /api/apps` (add), `POST /api/apps/update` (`{old_name, ...fields}`), `POST /api/apps/remove`, `POST /api/start`, `POST /api/stop`, `POST /api/kill` is **not** provided (spec: no stopping unmanaged processes). Errors → `{"error": msg}` with 400/403/404.

- [ ] Tests: `test_post_without_header_403`, `test_post_bad_host_403`, `test_add_via_api_then_status`, `test_serve_background_idempotent` (`apps serve --background --port P` twice → both exit 0, one process).
- [ ] Page: plain HTML/CSS/JS embedded as a string; polls `/api/status` every 3 s; rows per spec sketch; Add/Edit form (name, port, description, command, directory); Register on unregistered rows prefills port and command; Log in a `<pre>` panel.
- [ ] Commit.

### Task 5: Deploy and proxy-browser

- [ ] `apps/scripts/config.yaml`: add `apps` → `~/.local/bin/apps`, `0755`.
- [ ] `proxy-browser`: with no URL, run `ssh HOST 'apps serve --background'` (warn and fall back to opening a blank window if it fails) and pick `http://HOST.home:7000/` if `ssh HOST getent hosts HOST.home` succeeds, else `http://localhost:7000/`. Update `--help` (Arguments → URL default, What it changes). Option `--no-apps` to skip.
- [ ] Tests in `test-scripts.sh`: with the stub ssh, `proxy-browser -n koi` prints `ssh koi apps serve --background` and opens `http://localhost:7000/`; with `--no-apps` neither. Update the test count.
- [ ] README mention if scripts are listed there. Commit.

# Design: `proxy-hub`, a launcher page for a remote host's web apps

> Renamed from `proxy-hub` to `proxy-hub` after first testing, to pair with `proxy-browser`
> and avoid a generic name. The header is `X-Proxy-Hub`, and the files live under
> `~/.config/proxy-hub/` and `~/.local/state/proxy-hub/`.

## Why

From the laptop, `proxy-browser koi` opens a browser whose `localhost` is koi's.
koi runs many web servers for development tools. Some are long-running, some
are started now and then. Today you have to remember each port and start each
server by hand in a shell on koi.

The goal is one page, `http://koi.home:<port>`, that lists koi's apps and lets
you open, register, start and stop them from the browser.

## Goals

- **Register apps.** Each app has a name, a port, a description and, optionally,
  a command to launch it and a directory to run it from. You can register from
  the page or from the shell (`proxy-hub add ...`).
- **See what's up.** Registered apps show as up or down. Ports that are listening
  but not registered show in their own list, with a Register button that fills
  in the port and the process's command line.
- **Launch and stop.** An app that has a command and is down can be launched
  from the page. An app launched this way can be stopped from the page.
- **Open from `proxy-browser`.** `proxy-browser koi` opens the page when no URL
  is given.
- **The same actions from the shell:** `proxy-hub add|rm|ls|start|stop|serve`.

## Non-goals

- Per-app hostnames (`grafana.koi.home`) and a reverse proxy. That's option B,
  a possible later step. The registry should not need to change for it.
- https.
- Docker or systemd services. These are development tools that don't get
  deployed like that.
- Restarting apps that crash, or starting them again after a reboot.
- Several users on one host.

## Anti-goals (failure even if it technically works)

- A page in the same browser from any other site can make koi run a command.
- The page can be reached from anywhere other than koi itself (it's only for
  use through the ssh proxy).
- Stop leaves the app's child processes running (e.g. `npm run dev` stops but
  the `node` under it keeps the port).
- The page ends a process it didn't start without asking first.
- Installing it needs packages beyond what hosts already have.

## Approaches

| | What | Trade-off |
|---|---|---|
| A | A small program on koi serves the page and the registry. Links are `localhost:PORT`. | Cheap, with nothing new to install. Apps share cookies (they're not separated by port) and a link breaks when an app's port changes. |
| B | A plus Caddy, giving each app its own hostname. | Stable links and separate cookies, but a Caddy install and service on every host. |
| C | Off the shelf: Homepage, optionally with portless. | Polished, but Docker-centric and edited as YAML. Can't launch or stop commands. |

**Chosen: A** (user's decision, after launch and stop were added to the goals).
Only a program running on koi can register, find listening ports, and start or
stop commands, so that program is the main piece either way. B only adds names
on top and stays a later step.

**Running launched apps: `nohup`** (user's decision), rather than a tmux window
or a systemd user unit per app. It needs neither, and the output goes to a log
file the page can show. The cost is that you can't type into a running app.

## Design

### Pieces

- `apps/scripts/files/proxy-hub`: one Python 3 script using only the standard
  library, installed to `~/.local/bin/proxy-hub` like the other scripts. It is both
  the command line tool and, with `proxy-hub serve`, the web server.
- `proxy-browser`: when no URL is given, open `http://koi.home:<port>/`
  (see Hostname), after making sure the server is running on the host.

### Registry

`~/.config/proxy-hub/apps.json`, a list of entries:

```json
[
  {"name": "claude-review", "port": 4779, "description": "review UI",
   "command": "claude-review serve", "cwd": "~/git/dotfiles"}
]
```

`name` and `port` are required and each must be unique. A name can have spaces
(up to 60 characters, no `/`, not starting with `.`). Its files use the name
with anything but letters, digits, `.`, `_` and `-` turned into `-` ("My Docs"
→ `My-Docs.pid`), so two names that would share files are refused. `command` and `cwd` are
optional. JSON because Python's standard library can read and write it. The
file is written atomically (write a temp file, then rename), so the page and
the shell can't corrupt it between them.

### State of launched apps

`~/.local/state/proxy-hub/<name>.pid` and `<name>.log`.

- **Launch:** `nohup setsid sh -c "<command>" >> <name>.log 2>&1 &` in `cwd`.
  `setsid` puts it in a new process group, so stop can kill the app and its
  children together. The pid file records the pid and the process's start time
  (from `/proc/<pid>/stat`), so a reused pid isn't mistaken for the app.
- **Stop:** TERM to the process group, wait up to 5 seconds, then KILL. Only
  for apps with a valid pid file.
- **Terminate** (added after first testing): for a port held by a process the
  page didn't start, registered or not, the page shows its pid and command and
  a Terminate button. It asks first, then sends TERM to that pid (not its
  group, which may be a shell's job), and KILL after 5 seconds. The request
  carries the pid the page showed, and is refused if another process now holds
  the port. `proxy-hub terminate PORT` does the same from the shell.
- **Up or down** comes from whether the port accepts a connection, not from
  the pid. An app launched but not yet listening shows as "starting" for as
  long as its process is alive.

### Listening ports

The server parses `ss -ltnpH` and lists loopback and wildcard TCP listeners
owned by the current user, with each one's pid and command line from
`/proc/<pid>/cmdline`. It leaves out registered ports and its own port.

### Server

- `proxy-hub serve` listens on `127.0.0.1` only. Port 7000 by default, `--port` to
  change it.
- `proxy-hub serve --background` starts it with `nohup` if it isn't already running,
  and returns at once. `proxy-browser` runs this over ssh before opening the
  page, so nothing on the host has to start it at boot.
- **Protection against other sites in the same browser:** every request that
  changes something must be a `POST` with a JSON body and the header
  `X-Proxy-Hub: 1`, and its `Host` must be `<host>.home:<port>`, `localhost:<port>` or
  `127.0.0.1:<port>`. A browser won't send a custom header to another site
  without permission, and the `Host` check stops DNS rebinding.
- The page is one HTML file inside the script. It refreshes the status every
  few seconds.

### The page

```
koi hub                                             [ + Add ]
─────────────────────────────────────────────────────────────
● claude-review   :4779  review UI        [Open] [Stop] [Log]
○ storybook       :6006  components       [Launch]
◐ docs            :3000  (starting)              [Stop] [Log]
○ grafana         :3001  dashboards       (no command)
─────────────────────────────────────────────────────────────
Listening, not registered
  :8080  python3 -m http.server 8080              [Register]
  :5173  node .../vite                            [Register]
```

Each row also has edit and remove. Log shows the last 200 lines of the log file.

### Hostname

The page's name is `<host>.home`, where `<host>` is the short hostname
(`koi.home` on koi), so every host gets its own (my call). With `socks5://`, koi
resolves names, so `koi.home` needs a line in koi's `/etc/hosts`:
`127.0.0.1 koi.home`. That needs sudo, so the scripts app
doesn't add it. Instead, `proxy-hub` prints the line to add, and `proxy-browser`
checks with `ssh HOST getent hosts HOST.home` and opens
`http://localhost:7000/` until it's there. Port 80 isn't used: a normal
user can't listen on it.

### Command line

`proxy-hub --help` follows the global script rules (usage, every option, defaults,
examples, what it changes).

```
proxy-hub ls                         registered apps, up/down, and unregistered ports
proxy-hub add NAME PORT [-d DESC] [-c CMD] [-C DIR]
proxy-hub rm NAME
proxy-hub start NAME | proxy-hub stop NAME
proxy-hub serve [--port N] [--background]
```

## Testing

- Unit tests for the registry, parsing `ss` output, and pid validation, using a
  temp `HOME`.
- An end-to-end test in `test/apps/test-scripts.sh`: register an app whose
  command is `python3 -m http.server`, start it, see it up, stop it, and check
  that nothing is still listening on that port.
- A request without `X-Proxy-Hub`, or with another `Host`, is refused.

## Left to the builder

- How the page looks, within the sketch above.
- The name `proxy-hub` is generic: check that nothing on the hosts already uses it
  (my call is to keep it, as it's short to type).
- Where `ss` isn't installed (e.g. macOS hosts), the unregistered list is empty
  and the page says why.

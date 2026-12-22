#!/usr/bin/env bash
# test-scripts.sh - Scripts module tests

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEST_DIR="$(dirname "$SCRIPT_DIR")"
ROOT_DIR="$(dirname "$TEST_DIR")"

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

pass() { echo -e "${GREEN}✓${NC} $1"; }
fail() { echo -e "${RED}✗${NC} $1"; exit 1; }
info() { echo -e "${BLUE}ℹ${NC} $1"; }

echo "======================================"
echo "Scripts Module Tests"
echo "======================================"
echo

# Setup test environment
setup_test() {
    local test_id="scriptstest"
    TEST_STATE="/tmp/dotfiles-test-$test_id"
    TEST_HOME="/tmp/home-test-$test_id"

    rm -rf "$TEST_STATE" "$TEST_HOME"
    mkdir -p "$TEST_STATE/apps" "$TEST_HOME"

    export STATE_DIR="$TEST_STATE"
    export HOME="$TEST_HOME"
    export XDG_STATE_HOME="$TEST_HOME/.xdg-state"
}

cleanup_test() {
    local test_id="scriptstest"
    rm -rf "/tmp/dotfiles-test-$test_id" "/tmp/home-test-$test_id"
}

setup_test
cd "$ROOT_DIR/apps/scripts"

# Test 1: Source scripts exist
info "Test 1: Check source scripts exist"
if [[ -f "files/git-branch-clean" ]] && [[ -f "files/extract" ]]; then
    pass "Source scripts exist"
else
    fail "Missing source scripts"
fi

# Test 2: Source scripts are executable
info "Test 2: Check source scripts are executable"
if [[ -x "files/git-branch-clean" ]] && [[ -x "files/extract" ]]; then
    pass "Source scripts are executable"
else
    fail "Source scripts not executable"
fi

# Test 3: Config.yaml has correct app info
info "Test 3: Check config.yaml structure"
if grep -q "name: scripts" config.yaml; then
    pass "Config has correct app name"
else
    fail "Config app name incorrect"
fi

# Test 4: Config maps to ~/.local/bin/
info "Test 4: Config targets ~/.local/bin/"
if grep -q "~/.local/bin/" config.yaml; then
    pass "Scripts target ~/.local/bin/"
else
    fail "Scripts don't target ~/.local/bin/"
fi

# Test 5: Config sets mode 0755
info "Test 5: Config sets executable permissions"
if grep -q "0755" config.yaml; then
    pass "Scripts set to mode 0755"
else
    fail "Scripts not set to 0755"
fi

# Test 6: Install deploys scripts
info "Test 6: Install and verify scripts"
./configure.sh install --no-backup &>/dev/null
if [[ -f "$HOME/.local/bin/git-branch-clean" ]] && [[ -f "$HOME/.local/bin/extract" ]]; then
    pass "Scripts installed to ~/.local/bin/"
else
    fail "Scripts not installed correctly"
fi

# Test 7: Installed scripts are executable
info "Test 7: Installed scripts have correct permissions"
if [[ -x "$HOME/.local/bin/git-branch-clean" ]] && [[ -x "$HOME/.local/bin/extract" ]]; then
    pass "Installed scripts are executable"
else
    fail "Installed scripts not executable"
fi

# Test 8: git-branch-clean has valid bash syntax
info "Test 8: git-branch-clean has valid syntax"
if bash -n files/git-branch-clean; then
    pass "git-branch-clean has valid bash syntax"
else
    fail "git-branch-clean has syntax errors"
fi

# Test 9: extract has valid bash syntax
info "Test 9: extract has valid syntax"
if bash -n files/extract; then
    pass "extract has valid bash syntax"
else
    fail "extract has syntax errors"
fi

# Test 10: extract handles known formats
info "Test 10: extract handles common archive formats"
if grep -q "tar.gz" files/extract && grep -q "zip" files/extract && grep -q "tar.xz" files/extract; then
    pass "extract handles tar.gz, zip, tar.xz"
else
    fail "extract missing common format handlers"
fi

# Test 11: Uninstall removes scripts
info "Test 11: Uninstall removes scripts"
./configure.sh uninstall &>/dev/null
if [[ ! -f "$HOME/.local/bin/git-branch-clean" ]] && [[ ! -f "$HOME/.local/bin/extract" ]]; then
    pass "Scripts removed on uninstall"
else
    fail "Scripts not removed on uninstall"
fi

# Test 12: fuzzy-grep's preview starts with the full path of a long filename
info "Test 12: fuzzy-grep preview shows the full path"
long_path="/some/dir/a_really_long_descriptive_filename_that_only_differs_at_the_end_alpha.txt"
matches="$TEST_STATE/matches"
printf '%s:7:needle\n/other/file:9:needle\n' "$long_path" > "$matches"
preview=$(files/fuzzy-grep --show-matches "$matches" "$long_path" | sed -E $'s/\x1b\\[[0-9;]*m//g')
if [[ "$(head -n1 <<< "$preview")" == "$long_path" ]] && grep -q '^L7: needle$' <<< "$preview" \
    && ! grep -q 'L9' <<< "$preview"; then
    pass "Preview starts with the full path and lists only that file's matches"
else
    fail "Unexpected preview output: $preview"
fi

# Test 13: fuzzy-grep's file list leaves room for long filenames
info "Test 13: fuzzy-grep file list uses the full popup width"
if grep -q -- '--preview-window=down:' files/fuzzy-grep && grep -q -- '--keep-right' files/fuzzy-grep \
    && grep -q -- '--with-nth=2' files/fuzzy-grep; then
    pass "File list is full width, relative, and keeps the end of long paths"
else
    fail "File list options changed"
fi

# proxy-browser runs against a stub ssh and browser, in dry-run mode
stub_bin="$TEST_STATE/stub-bin"
mkdir -p "$stub_bin"
printf '#!/usr/bin/env bash\n[[ "$1" == -G ]] && [[ -n "${FAKE_DF:-}" ]] && echo "dynamicforward $FAKE_DF"\nexit 0\n' \
    > "$stub_bin/ssh"
chmod +x "$stub_bin/ssh"
pb() { PATH="$stub_bin:$PATH" PROXY_BROWSER=/bin/true files/proxy-browser -n -a "$@" 2>&1; }

# Test 14: proxy-browser starts a proxy and proxies localhost through it
info "Test 14: proxy-browser starts a SOCKS proxy and routes localhost through it"
out=$(pb -p 47811 koi http://localhost:4779/)
if grep -q -- '^ssh -fN .*-D 127.0.0.1:47811 koi' <<< "$out" \
    && grep -q -- '--proxy-server=socks5://127.0.0.1:47811' <<< "$out" \
    && grep -q -- '--proxy-bypass-list=\\<-loopback\\>' <<< "$out" \
    && grep -q -- 'proxy-browser/koi-true .*http://localhost:4779/' <<< "$out"; then
    pass "Proxy started on the port, localhost not bypassed, per-host profile"
else
    fail "Unexpected proxy-browser output: $out"
fi

# Test 15: a DynamicForward in ssh config sets the port, and isn't requested twice
info "Test 15: proxy-browser uses the host's DynamicForward"
out=$(FAKE_DF='[127.0.0.1]:47812' pb koi)
if grep -q -- '^ssh -fN ' <<< "$out" && ! grep -q -- ' -D ' <<< "$out" \
    && grep -q -- 'socks5://127.0.0.1:47812' <<< "$out"; then
    pass "Port comes from ssh config"
else
    fail "DynamicForward not used: $out"
fi

# Test 16: proxy-browser rejects bad input
info "Test 16: proxy-browser rejects a missing host and a bad port"
if ! pb >/dev/null && ! pb -p abc koi >/dev/null && bash -n files/proxy-browser; then
    pass "Missing host and bad port are errors"
else
    fail "proxy-browser accepted bad input"
fi

# bootstrap-hosts runs against a stub ssh and dotfiles, in dry-run mode. STUB_PROBE sets
# each host's check result: 0 can reach the repos, 1 can't, 255 ssh fails.
bh_bin="$TEST_STATE/bh-bin"
mkdir -p "$bh_bin"
cat > "$bh_bin/ssh" <<'EOF_STUB'
#!/usr/bin/env bash
host=""
while (($#)); do
    case "$1" in -o|-p|-F) shift 2 ;; -*) shift ;; *) host="$1"; shift; break ;; esac
done
if [[ "$*" == "sh -s -- "* ]]; then
    cat >/dev/null
    for kv in ${STUB_PROBE:-}; do
        [[ "${kv%%=*}" == "$host" ]] && { [[ "${kv#*=}" == 1 ]] && echo "cannot fetch bootstrap.sh over https"; exit "${kv#*=}"; }
    done
fi
exit 0
EOF_STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$bh_bin/dotfiles"
chmod +x "$bh_bin/ssh" "$bh_bin/dotfiles"
bh() { PATH="$bh_bin:$PATH" files/bootstrap-hosts -n "$@" 2>&1 </dev/null; }

# Test 17: each host goes the way its check says
info "Test 17: bootstrap-hosts bootstraps reachable hosts and pushes to the rest"
rc=0
out=$(STUB_PROBE="web1=0 lab2=1 gone=255" bh --hosts-repo git@github.com:me/hosts.git \
    --profile minimal web1 lab2 gone) || rc=$?
if [[ "$rc" -ne 0 ]] \
    && grep -q "^ssh -A -t web1 .*bootstrap.sh.* | bash -s -- --hosts-dir 'git@github.com:me/hosts.git' '--yes' '--profile' 'minimal'" <<< "$out" \
    && grep -q "dotfiles init --remote --yes --profile minimal lab2$" <<< "$out" \
    && grep -q "lab2: init --remote (cannot fetch bootstrap.sh over https)" <<< "$out" \
    && grep -q "gone: skipped" <<< "$out" && ! grep -q -- "-t gone\|remote.* gone$" <<< "$out"; then
    pass "Bootstrap, init --remote and skip each go to the right host"
else
    fail "Unexpected bootstrap-hosts output (rc $rc): $out"
fi

# Test 18: --ask drops --yes, and none sends no hosts repo
info "Test 18: bootstrap-hosts --ask and --hosts-repo none"
out=$(STUB_PROBE="web1=0 lab2=1" bh --ask --hosts-repo none web1 lab2)
if grep -q -- "--hosts-dir 'none'\"\$" <<< "$out" && grep -q "init --remote lab2$" <<< "$out" \
    && ! grep -q -- '--yes' <<< "$out"; then
    pass "Questions are asked on each host, and no hosts repo is cloned"
else
    fail "Unexpected bootstrap-hosts --ask output: $out"
fi

# Test 19: bootstrap-hosts explains itself and rejects bad input
info "Test 19: bootstrap-hosts help and errors"
printf 'Host *\n  User x\n' > "$TEST_STATE/ssh-config-empty"
if [[ "$(PATH="$bh_bin:$PATH" files/bootstrap-hosts --help)" == *$'\nExamples:'* ]] \
    && ! bad_opt=$(bh --bogus) && [[ "$bad_opt" == *--help* ]] \
    && ! no_hosts=$(bh -F "$TEST_STATE/ssh-config-empty") && [[ "$no_hosts" == *"no hosts found"* ]] \
    && bash -n files/bootstrap-hosts; then
    pass "Help prints, a bad option and an empty host list are errors"
else
    fail "bootstrap-hosts help or errors changed"
fi

# Test 20: with no URL, proxy-browser starts and opens the host's proxy-hub page
info "Test 20: proxy-browser opens the proxy-hub page by default"
out=$(pb -p 47813 koi)
no_hub=$(pb -p 47813 --no-hub koi)
if grep -q '^ssh -o ConnectTimeout=10 koi .*proxy-hub\\ serve\\ --background' <<< "$out" \
    && grep -q -- 'proxy-browser/koi-true .*http://localhost:7000/' <<< "$out" \
    && ! grep -q 'proxy-hub\\ serve' <<< "$no_hub" && ! grep -q 'localhost:7000' <<< "$no_hub"; then
    pass "Starts proxy-hub on the host and opens its page; --no-hub doesn't"
else
    fail "Unexpected proxy-browser proxy-hub output: $out // $no_hub"
fi

# proxy-browser finds these stub browsers by name, before any that are installed
for b in google-chrome firefox brave-browser; do
    printf '#!/usr/bin/env bash\necho "$@" > "%s/%s.args"\n' "$TEST_STATE" "$b" > "$stub_bin/$b"
    chmod +x "$stub_bin/$b"
done
pbn() { PATH="$stub_bin:$PATH" files/proxy-browser "$@" 2>&1; }

# Test 21: --browser picks the browser, each with a profile of its own
info "Test 21: proxy-browser --browser picks the browser"
chrome=$(pbn -n -a --no-hub -p 47814 --browser chrome koi)
brave=$(pbn -n -a --no-hub -p 47814 -b brave koi)
if grep -q "^$stub_bin/google-chrome .*proxy-browser/koi " <<< "$chrome" \
    && grep -q "^$stub_bin/brave-browser .*proxy-browser/koi-brave .*--proxy-server=" <<< "$brave"; then
    pass "Runs the named browser with its own profile"
else
    fail "Unexpected browser: $chrome // $brave"
fi

# Test 22: an unknown browser is an error that lists the installed ones
info "Test 22: proxy-browser rejects an unknown browser"
if ! out=$(pbn -n -a --no-hub -p 47814 -b netscape koi) && grep -q 'netscape' <<< "$out" \
    && grep -q 'Installed: .*chrome.*firefox' <<< "$out"; then
    pass "Error lists the installed browsers"
else
    fail "Unexpected output: $out"
fi

# Test 23: the saved default is used, below PROXY_BROWSER and --browser
info "Test 23: proxy-browser --set-default saves the browser"
pbn --set-default brave >/dev/null
saved=$(pbn -n -a --no-hub -p 47814 koi)
env_wins=$(PROXY_BROWSER=chrome pbn -n -a --no-hub -p 47814 koi)
flag_wins=$(PROXY_BROWSER=chrome pbn -n -a --no-hub -p 47814 -b firefox koi)
rejected=0; pbn --set-default netscape >/dev/null || rejected=1
still=$(pbn -n -a --no-hub -p 47814 koi)
pbn --set-default auto >/dev/null
auto=$(pbn -n -a --no-hub -p 47814 koi)
if grep -q "^$stub_bin/brave-browser " <<< "$saved" && grep -q "^$stub_bin/google-chrome " <<< "$env_wins" \
    && grep -q "^$stub_bin/firefox " <<< "$flag_wins" && ((rejected)) \
    && grep -q "^$stub_bin/brave-browser " <<< "$still" && grep -q "^$stub_bin/google-chrome " <<< "$auto"; then
    pass "Default is saved, overridden, validated and cleared"
else
    fail "Unexpected default: $saved // $env_wins // $flag_wins // $rejected // $still // $auto"
fi

# From here ssh is a stub that really listens on the proxy port. While $TEST_STATE/deny
# exists it refuses to log in. Each start is a line in ssh.log.
cat > "$stub_bin/ssh" <<'EOF_STUB'
#!/usr/bin/env python3
import os, re, socket, sys, time
args = " ".join(sys.argv[1:])
if "-fN" not in sys.argv:
    sys.exit(0)
state = os.environ["TEST_STATE"]
with open(state + "/ssh.log", "a") as log:
    log.write(args + "\n")
if os.path.exists(state + "/deny"):
    sys.exit("koi: Permission denied (publickey).")
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(re.search(r"-D 127\.0\.0\.1:(\d+)", args).group(1))))
s.listen(50)
if os.fork():
    os._exit(0)
null = os.open(os.devnull, os.O_RDWR)
for fd in (0, 1, 2):
    os.dup2(null, fd)
while True:
    s.accept()[0].close()
EOF_STUB
export TEST_STATE
port_open() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }
wait_for() { local n; for ((n = 0; n < 60; n++)); do "$@" && return 0; sleep 0.25; done; return 1; }
trap 'for p in 47815 47816; do pbn --stop -p $p koi >/dev/null || true; done' EXIT

# For test 28, which needs 30s: pause a second watcher now, as a sleeping laptop would,
# and resume it while the other tests run
pbn -a --no-hub -p 47816 -b chrome koi >/dev/null
sleep 1
slept_ssh=$(pgrep -f 'stub-bin/ssh -fN .*47816 koi')
slept_watcher=$(pgrep -f 'proxy-browser --watch 47816 koi')
kill -STOP "$slept_watcher"
(sleep 30; kill -CONT "$slept_watcher") &
resumed=$!

# Test 24: Firefox gets its proxy settings from its profile
info "Test 24: proxy-browser sets up a Firefox profile"
pbn -a --no-hub -p 47815 -b firefox koi http://localhost:4779/ >/dev/null
wait_for test -s "$TEST_STATE/firefox.args" || fail "Firefox wasn't started"
ff_profile=$(sed -n 's/^--profile \(.*\) http:.*/\1/p' "$TEST_STATE/firefox.args")
if [[ "$ff_profile" == *proxy-browser/koi-firefox ]] \
    && grep -q '"network.proxy.socks_port", 47815' "$ff_profile/user.js" \
    && grep -q '"network.proxy.allow_hijacking_localhost", true' "$ff_profile/user.js"; then
    pass "Profile sends localhost through the proxy"
else
    fail "Unexpected Firefox profile: $(cat "$TEST_STATE/firefox.args")"
fi

# Test 25: a dropped connection comes back by itself
info "Test 25: proxy-browser restarts a proxy that dropped"
pbn -a --no-hub -p 47815 -b chrome koi >/dev/null   # a second run must not add a second watcher
watchers=$(pgrep -f 'proxy-browser --watch 47815 koi' | wc -l)
pkill -f 'stub-bin/ssh -fN .*47815 koi'
wait_for eval '! port_open 47815' || fail "The stub proxy didn't stop"
if wait_for port_open 47815 && [[ "$watchers" -eq 1 ]] \
    && tail -1 "$TEST_STATE/ssh.log" | grep -q 'BatchMode=yes'; then
    pass "One watcher, and it reconnected without prompting"
else
    fail "Proxy didn't come back (watchers: $watchers): $(cat "$TEST_STATE/ssh.log")"
fi

# Test 26: a refused login is not retried over and over
info "Test 26: proxy-browser backs off when the login is refused"
touch "$TEST_STATE/deny"; : > "$TEST_STATE/ssh.log"
pkill -f 'stub-bin/ssh -fN .*47815 koi'
wait_for test -s "$TEST_STATE/ssh.log" || fail "The watcher didn't try to reconnect"
sleep 12
tries=$(wc -l < "$TEST_STATE/ssh.log")
rm "$TEST_STATE/deny"
if [[ "$tries" -eq 1 ]]; then pass "One try, then a long wait"
else fail "Tried $tries times in 12s"; fi

# Test 27: --stop ends the watcher and the proxy, for good
info "Test 27: proxy-browser --stop ends the watcher too"
pbn -a --no-hub -p 47815 -b chrome koi >/dev/null
port_open 47815 || fail "Rerunning didn't reconnect"
pbn --stop -p 47815 koi >/dev/null
sleep 6
if ! port_open 47815 && ! pgrep -f 'proxy-browser --watch 47815 koi' >/dev/null; then
    pass "Nothing left running"
else
    fail "Still running after --stop"
fi

# Test 28: after a sleep the connection is replaced at once, without waiting for ssh to
# notice that it's dead
info "Test 28: proxy-browser reconnects when the laptop wakes"
wait "$resumed"
new_ssh() { local p; p=$(pgrep -f 'stub-bin/ssh -fN .*47816 koi') && [[ "$p" != "$slept_ssh" ]] && port_open 47816; }
if wait_for new_ssh; then pass "New connection after waking"
else fail "Still on the old connection after waking"; fi

cleanup_test

echo
echo "======================================"
echo -e "${GREEN}All 28 scripts module tests passed!${NC}"
echo "======================================"

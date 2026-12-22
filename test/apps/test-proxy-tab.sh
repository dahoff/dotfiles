#!/usr/bin/env bash
# test-proxy-tab.sh - End-to-end tests of proxy-browser's default mode, with Docker containers as
# the hosts, so that their ports are apart from this machine's. Skipped without Docker.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$(dirname "$SCRIPT_DIR")")"
FILES="$ROOT_DIR/apps/scripts/files"

pass() { echo -e "\033[0;32m✓\033[0m $1"; }
fail() { echo -e "\033[0;31m✗\033[0m $1"; exit 1; }
info() { echo -e "\033[0;34mℹ\033[0m $1"; }

echo "======================================"
echo "proxy-browser tab tests (Docker)"
echo "======================================"
echo

if ! docker info >/dev/null 2>&1; then
    echo "Docker isn't running: skipping"
    exit 0
fi
docker build -q -t dotfiles-tab-test "$ROOT_DIR/test/docker/tab" >/dev/null

# The two parts are independent, each with hosts and ports of its own: run both at once
part=${1:-}
if [[ -z "$part" ]]; then
    out=$(mktemp)
    bash "$0" outages > "$out" 2>&1 & outages=$!
    rc=0
    bash "$0" ports || rc=1
    wait $outages || rc=1
    cat "$out"; rm -f "$out"
    ((rc)) || { echo; echo "All proxy-browser tab tests passed!"; }
    exit $rc
fi
if [[ "$part" == ports ]]; then h1=pbt1 h2=pbt2 P=23 Q=24; else h1=pbt3 h2=pbt4 P=25 Q=26; fi
c1=pbtab-$$-$h1 c2=pbtab-$$-$h2

T=$(mktemp -d /tmp/pbtab-XXXXXX)

pb() { "$FILES/proxy-browser" "$@"; }
cleanup() {
    kill $(jobs -p) 2>/dev/null || true
    pkill -CONT -f "proxy-browser --watch-tab ($h1|$h2)" 2>/dev/null || true
    for h in $h1 $h2; do pb --stop $h >/dev/null 2>&1 || true; done
    docker rm -f $c1 $c2 >/dev/null 2>&1 || true
    rm -rf "$T"
}
trap cleanup EXIT

# --- This machine: a home of its own, an ssh that knows the containers, a stub browser
mkdir -p "$T/home" "$T/bin"
ssh-keygen -q -t ed25519 -N '' -f "$T/key"
export HOME="$T/home" PATH="$T/bin:$PATH" T
unset XDG_STATE_HOME XDG_CONFIG_HOME XDG_DATA_HOME PROXY_BROWSER
free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
port1=$(free_port) port2=$(free_port)
cat > "$T/ssh_config" <<EOF
Host $h1
    Port $port1
Host $h2
    Port $port2
Host *
    HostName 127.0.0.1
    User testuser
    IdentityFile $T/key
    IdentitiesOnly yes
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    LogLevel ERROR
EOF
cat > "$T/bin/ssh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$T/ssh.log"
[[ "$1" == -F ]] || set -- -F "$T/ssh_config" "$@"
exec /usr/bin/ssh "$@"
EOF
printf '#!/usr/bin/env bash\necho "$@" > "$T/browser.args"\n' > "$T/bin/google-chrome"
chmod +x "$T/bin/"*

# --- The hosts
start_box() { docker run -d --init --name "$1" --hostname "${1##*-}" -p "127.0.0.1:$2:22" dotfiles-tab-test >/dev/null; }
box() { local b=$1; shift; docker exec -u testuser -e HOME=/home/testuser "$b" sh -c "PATH=/home/testuser/.local/bin:\$PATH; $*"; }
install_hub() { docker cp -q "$FILES/proxy-hub" "$1:/home/testuser/.local/bin/proxy-hub"; }
listen() {  # an app on port $2 of box $1, whose page says box:port
    box "$1" "mkdir -p ~/www/$2 && echo $1:$2 > ~/www/$2/index.html"
    docker exec -d -u testuser "$1" python3 -m http.server "$2" --bind "${3:-127.0.0.1}" -d "/home/testuser/www/$2"
}
start_box $c1 "$port1" & start_box $c2 "$port2" & wait
for b in $c1 $c2; do
    docker cp -q "$T/key.pub" $b:/home/testuser/.ssh/authorized_keys
    docker exec $b chown testuser:testuser /home/testuser/.ssh/authorized_keys
done
listen $c1 ${P}000; listen $c1 ${P}001 ::1; listen $c1 ${P}002; listen $c1 ${P}003; listen $c2 ${Q}000; listen $c2 ${P}000

try_for() { local end=$((SECONDS + $1)); shift; until "$@"; do ((SECONDS < end)) || return 1; sleep 0.3; done; }
get() { curl -s -m 3 "http://localhost:$1/" || true; }
serves() { [[ "$(get "$1")" == "$2:$1" ]]; }
closed() { ! (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }
page_api() {  # as the page's buttons do: page_api PORT PATH JSON
    curl -s -m 5 -H 'X-Proxy-Hub: 1' -H 'Content-Type: application/json' -d "$3" "http://localhost:$1$2"
}
laptop_state() { curl -s -m 5 "http://localhost:$hub/api/status" | python3 -c 'import json,sys; print([(l["forwarded"], l["busy"]) for l in json.load(sys.stdin)["laptops"]])'; }
page_says_busy() { [[ "$(laptop_state)" == *", [$1])]" ]]; }
master_pid() { pgrep -f "ssh .*-fN -M .*$1\.sock.* $1\$" || true; }

info "A host without proxy-hub is a clear error, and leaves nothing running"
if ! out=$(pb $h1 2>&1) && grep -q "proxy-hub" <<< "$out" && ! grep -q Traceback <<< "$out" \
    && [[ -z "$(master_pid $h1)" ]] && [[ ! -e "$T/browser.args" ]]; then
    pass "$(tail -1 <<< "$out")"
else fail "Unexpected: $out"; fi
install_hub $c1; install_hub $c2

info "Registered apps are forwarded; other listening ports aren't"
box $c1 "proxy-hub add web ${P}000 && proxy-hub add six ${P}001 && proxy-hub add later ${P}005" >/dev/null
out=$(pb $h1 2>&1) || fail "$out"
try_for 5 test -s "$T/browser.args" || fail "No browser: $out"
url=$(cat "$T/browser.args")
[[ "$url" =~ ^http://localhost:([0-9]+)/$ ]] || fail "Expected only a localhost URL, got: $url"
hub=${BASH_REMATCH[1]}
grep -q "<title>$h1 hub" <<< "$(get "$hub")" || fail "The page isn't on $hub"
serves ${P}000 $c1 || fail "${P}000 isn't forwarded"
serves ${P}001 $c1 || fail "${P}001 (IPv6 only on the host) isn't forwarded"
closed ${P}002 && closed ${P}003 || fail "An unregistered port was forwarded"
pass "Page and apps open in the normal browser, with no profile or proxy options"

if [[ "$part" == ports ]]; then

info "An app that starts after its port was forwarded works"
listen $c1 ${P}005
try_for 10 serves ${P}005 $c1 || fail "${P}005 doesn't work"
pass "No rerun needed"

info "The page's Forward and Stop forwarding buttons"
# A download that lasts through the changes shows that they don't disturb connections
docker exec -d -u testuser $c1 python3 -c '
import socket, sys, threading, time
def send(c):
    for i in range(40): c.sendall(b"x"); time.sleep(0.25)
    c.close()
s = socket.create_server(("127.0.0.1", int(sys.argv[1])))
while True: threading.Thread(target=send, args=(s.accept()[0],)).start()' ${P}009
box $c1 "proxy-hub add stream ${P}009" >/dev/null
try_for 10 eval '! closed ${P}009' || fail "${P}009 wasn't forwarded"
master=$(master_pid $h1)
(sleep 1; exec 3<>/dev/tcp/127.0.0.1/${P}009; cat <&3 > "$T/stream") & stream=$!
page_api "$hub" /api/forward "{\"port\": ${P}002}" | grep -q ok || fail "The page refused"
try_for 8 serves ${P}002 $c1 || fail "${P}002 wasn't forwarded"
closed ${P}003 || fail "${P}003 was forwarded too"
page_api "$hub" /api/unforward "{\"port\": ${P}002}" >/dev/null
try_for 8 closed ${P}002 || fail "${P}002 is still forwarded"
wait $stream
[[ "$(wc -c < "$T/stream")" -eq 40 && "$(master_pid $h1)" == "$master" ]] \
    || fail "An open connection was cut: $(wc -c < "$T/stream") of 40 bytes"
pass "Forwarded within seconds, undone again, and open connections carried on"

info "Registering and removing apps"
box $c1 "proxy-hub add three ${P}003" >/dev/null
try_for 8 serves ${P}003 $c1 || fail "The new app wasn't forwarded"
box $c1 "proxy-hub rm three" >/dev/null
try_for 8 closed ${P}003 || fail "The removed app is still forwarded"
pass "Followed without a rerun"

info "A port that's in use on this machine"
mkdir "$T/local"; echo local > "$T/local/index.html"
python3 -m http.server ${P}003 --bind ::1 -d "$T/local" >/dev/null 2>&1 & local_app=$!
try_for 5 eval '[[ "$(get ${P}003)" == local ]]' || fail "The local app didn't start"
page_api "$hub" /api/forward "{\"port\": ${P}003}" >/dev/null
try_for 8 page_says_busy ${P}003 || fail "The page doesn't know: $(laptop_state)"
[[ "$(get ${P}003)" == local ]] || fail "The local app was hidden"
if out=$(pb $h1 http://localhost:${P}003/ 2>&1); then fail "Opened the wrong app: $out"; fi
grep -q "${P}003.*in use" <<< "$out" || fail "Unclear error: $out"
kill $local_app; wait $local_app 2>/dev/null || true
try_for 12 serves ${P}003 $c1 || fail "Not forwarded once the port was free"
page_api "$hub" /api/unforward "{\"port\": ${P}003}" >/dev/null
pass "Left alone, reported on the page and in the terminal, forwarded once it's free"

info "Opening a URL whose port isn't registered"
rm "$T/browser.args"
out=$(pb $h1 http://localhost:${P}002/some/page 2>&1) || fail "$out"
try_for 5 test -s "$T/browser.args" || fail "No browser"
[[ "$(cat "$T/browser.args")" == http://localhost:${P}002/some/page ]] || fail "Wrong URL: $(cat "$T/browser.args")"
serves ${P}002 $c1 || fail "${P}002 isn't forwarded"
[[ "$(pgrep -fc 'proxy-browser --watch-tab '$h1'$')" -eq 1 && "$(master_pid $h1)" == "$master" ]] || fail "Reran the watcher or ssh"
pass "Forwards it, and reuses the running connection"

fi
page_api "$hub" /api/forward "{\"port\": ${P}002}" >/dev/null
try_for 8 serves ${P}002 $c1 || fail "${P}002 isn't forwarded"

info "A second host at the same time"
box $c2 "proxy-hub add two ${Q}000 && proxy-hub add clash ${P}000" >/dev/null
out=$(pb $h2 2>&1) || fail "$out"
hub2=$(sed -n 's/^hub=//p' "$HOME/.local/state/proxy-browser/$h2.tab")
[[ "$hub2" != "$hub" ]] && grep -q "<title>$h2 hub" <<< "$(get "$hub2")" || fail "No page for $h2 (on '$hub2')"
page_api "$hub2" /api/forward "{\"port\": ${Q}001}" | grep -q ok || fail "$h2's buttons don't work on port $hub2"
serves ${Q}000 $c2 || fail "${Q}000 isn't forwarded"
serves ${P}000 $c1 || fail "$h1 lost ${P}000"
grep -q ${P}000 <<< "$out" || fail "Didn't say that ${P}000 was skipped: $out"
pass "Its page moves to $hub2, and the clash on ${P}000 is reported"

if [[ "$part" == outages ]]; then

# The next two each need about 40s, so they run together, on different hosts
info "Laptop asleep ($h1), and network lost while awake ($h2)"
old1=$(master_pid $h1) old2=$(master_pid $h2)
watcher1=$(pgrep -f 'proxy-browser --watch-tab '$h1'$')
stream1=$(pgrep -f 'ssh .*'$h1'\.sock.*--follow' | tr '\n' ' ')
docker pause $c1 $c2 >/dev/null
kill -STOP $watcher1 $old1 $stream1
sleep 32
docker unpause $c1 $c2 >/dev/null
kill -CONT $watcher1 $old1 $stream1
woke=$SECONDS
try_for 20 eval '[[ -n "$(master_pid $h1)" && "$(master_pid $h1)" != "$old1" ]] && serves ${P}002 $c1' \
    || fail "$h1 didn't reconnect after waking"
serves ${P}000 $c1 && grep -q "$h1 hub" <<< "$(get "$hub")" || fail "$h1 isn't all back"
pass "$h1: a new connection $((SECONDS - woke))s after waking, with the extra port too"
try_for 45 eval '[[ -n "$(master_pid $h2)" && "$(master_pid $h2)" != "$old2" ]] && serves ${Q}000 $c2' \
    || fail "$h2 didn't reconnect"
pass "$h2: back $((SECONDS - woke))s after the network"
[[ "$(laptop_state | grep -o '(' | wc -l)" -eq 1 ]] || fail "The page counts this laptop twice: $(laptop_state)"

info "The host reboots, while another host wants one of its ports"
docker stop -t 1 $c1 >/dev/null
try_for 10 closed ${P}000 || fail "${P}000 is still open"
sleep 8
closed ${P}000 || fail "$h2 took ${P}000 while $h1 was away"
docker start $c1 >/dev/null
listen $c1 ${P}000
try_for 40 serves ${P}000 $c1 || fail "${P}000 didn't come back"
try_for 10 eval 'grep -q "$h1 hub" <<< "$(get "$hub")"' || fail "The page didn't come back"
pass "Reconnected, and started the page again"

info "An older page server is replaced after an update"
docker exec $c1 sh -c 'echo "# newer" >> /home/testuser/.local/bin/proxy-hub'
before=$(curl -s "http://localhost:$hub/api/status" | grep -o '"build": "[^"]*"')
pb $h1 >/dev/null 2>&1 || fail "Failed after an update"
after=$(curl -s "http://localhost:$hub/api/status" | grep -o '"build": "[^"]*"')
[[ -n "$after" && "$before" != "$after" ]] || fail "Still the old server: $before, $after"
pass "The page runs the installed version"

info "The host refuses the login"
docker exec $c2 mv /home/testuser/.ssh/authorized_keys /home/testuser/.ssh/off
: > "$T/ssh.log"
kill "$(master_pid $h2)"
try_for 20 grep -q -- '-fN -M' "$T/ssh.log" || fail "Didn't try to reconnect"
sleep 12
tries=$(grep -c -- '-fN -M' "$T/ssh.log")
[[ "$tries" -eq 1 ]] || fail "Tried $tries times in 12s"
docker exec $c2 mv /home/testuser/.ssh/off /home/testuser/.ssh/authorized_keys
pb $h2 >/dev/null 2>&1 || fail "Rerunning didn't reconnect"
serves ${Q}000 $c2 || fail "Rerunning didn't restore the forwards"
pass "Backs off, and rerunning reconnects at once"

exit 0
fi

info "--stop"
pb --stop $h1 >/dev/null
sleep 6
closed "$hub" && closed ${P}002 || fail "Ports are still open"
try_for 10 serves ${P}000 $c2 || fail "$h2 didn't take over the port they clashed on"
if pgrep -f 'proxy-browser --watch-tab '$h1'$' >/dev/null || [[ -n "$(master_pid $h1)" ]]; then fail "Still running"; fi
serves ${Q}000 $c2 || fail "$h2 stopped as well"
try_for 5 eval '[[ -z "$(box $c1 "ls ~/.local/state/proxy-hub/clients")" ]]' || fail "$h1 still lists this laptop"
pb --stop $h1 | grep -q "No proxy" || fail "A second --stop should find nothing"
pass "Everything for that host is gone, and the other host takes over the clashing port"

info "Options and URLs"
tab=$(pb -n $h1 localhost:${P}002) window=$(pb -n --fwd-all $h1)
if grep -q "google-chrome http://localhost:${P}002" <<< "$tab" && ! grep -q -- '--proxy-server' <<< "$tab" \
    && grep -q -- '--proxy-server' <<< "$window"; then
    pass "Tabs are the default, --fwd-all overrides it, and http:// is optional"
else fail "Unexpected: $tab // $window"; fi
for bad in "-p 1081 $h1" "--no-hub $h1" "$h1 http://intranet/" "$h1 http://localhost/"; do
    if out=$(pb -n $bad 2>&1) || ! grep -q -- '--fwd-all' <<< "$out"; then fail "'$bad' should point at --fwd-all: $out"; fi
done
pass "What only a window can do is an error that says so"

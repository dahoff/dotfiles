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
pb() { PATH="$stub_bin:$PATH" PROXY_BROWSER=/bin/true files/proxy-browser -n "$@" 2>&1; }

# Test 14: proxy-browser starts a proxy and proxies localhost through it
info "Test 14: proxy-browser starts a SOCKS proxy and routes localhost through it"
out=$(pb -p 47811 koi http://localhost:4779/)
if grep -q -- '^ssh -fN .*-D 127.0.0.1:47811 koi' <<< "$out" \
    && grep -q -- '--proxy-server=socks5://127.0.0.1:47811' <<< "$out" \
    && grep -q -- '--proxy-bypass-list=\\<-loopback\\>' <<< "$out" \
    && grep -q -- 'proxy-browser/koi .*http://localhost:4779/' <<< "$out"; then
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
    && grep -q -- 'proxy-browser/koi .*http://localhost:7000/' <<< "$out" \
    && ! grep -q 'proxy-hub\\ serve' <<< "$no_hub" && ! grep -q 'localhost:7000' <<< "$no_hub"; then
    pass "Starts proxy-hub on the host and opens its page; --no-hub doesn't"
else
    fail "Unexpected proxy-browser proxy-hub output: $out // $no_hub"
fi

cleanup_test

echo
echo "======================================"
echo -e "${GREEN}All 20 scripts module tests passed!${NC}"
echo "======================================"

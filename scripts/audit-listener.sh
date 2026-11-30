#!/usr/bin/env bash
# Assert that the built Bastion listens only on loopback, and refuses a request
# from a web page or a rebound name.
#
# This replaces cupertino's `scripts/audit-network.sh`, and the replacement was
# forced: that script asserted the app made no network calls at all, and Bastion
# has to open a listening socket, so the claim is gone. It could not simply be
# dropped — "a marketing claim CI can check" is the property worth keeping, not
# the particular claim — so this asserts the security rules in Gateway.swift
# instead:
#
#   1. bind 127.0.0.1 explicitly, never 0.0.0.0
#   2. validate Origin
#   3. validate Host (anti-DNS-rebinding)
#   4. per-client bearer token
#   5. no secret in any file a client reads
#   6. bounded cost before authentication: a connection cap and a request deadline
#
# Rules 2 and 3 are why this exists at all. CVE-2025-49596 was Anthropic's own
# MCP Inspector: a listener, no CSRF protection, and a visited web page could
# reach it and execute code. The rust-sdk and FastMCP DNS-rebinding advisories
# share the root cause — no rebinding protection by default on localhost.
# Bastion holds every credential the user owns, so these are asserted rather
# than intended.
#
#   scripts/audit-listener.sh [path/to/Bastion.app]

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:-$ROOT/apps/apple/.build/Build/Products/Debug/Bastion.app}"
BINARY="$APP/Contents/MacOS/Bastion"
PORT="${BASTION_PORT:-8720}"

fail() { printf '  \033[31mFAIL\033[0m  %s\n' "$*"; FAILURES=$((FAILURES + 1)); }
pass() { printf '  \033[32mok\033[0m    %s\n' "$*"; }
FAILURES=0

[ -x "$BINARY" ] || { echo "no build at $APP — run \`make app\` first"; exit 2; }

echo ""
echo "Source rules"

# ── Rule 1, statically. The runtime check below proves what this build does;
# this proves the code cannot be talked into doing otherwise by a setting.
if grep -rn "INADDR_ANY\|\"0\.0\.0\.0\"" "$ROOT/apps/apple/Bastion" >/dev/null 2>&1; then
  fail "the source mentions INADDR_ANY or 0.0.0.0"
else
  pass "no INADDR_ANY or 0.0.0.0 anywhere in the app source"
fi

if grep -qn "INADDR_LOOPBACK" "$ROOT/apps/apple/Bastion/Gateway.swift"; then
  pass "the listener binds INADDR_LOOPBACK"
else
  fail "Gateway.swift does not bind INADDR_LOOPBACK"
fi

# There are TWO listeners now. The OAuth callback binds a socket of its own --
# on purpose, because a redirect arrives with no bearer token and routing it
# through the gateway would mean a carve-out in front of the very check rules 2,
# 3 and 4 exist to enforce. A second socket is the cheaper answer, but only if it
# is held to rule 1 as well: an audit that vouches for one listener and ignores
# the other is worse than no audit, because it reads as if it covered both.
if grep -qn "INADDR_LOOPBACK" "$ROOT/apps/apple/Bastion/RemoteOAuthCallback.swift"; then
  pass "the OAuth callback listener binds INADDR_LOOPBACK too"
else
  fail "RemoteOAuthCallback does not bind INADDR_LOOPBACK"
fi

# And that it is the only other one. A third listener added later must show up
# here as a failure rather than pass unnoticed.
listeners="$(grep -rlnE "(Darwin\.)?listen\([a-zA-Z]" "$ROOT/apps/apple/Bastion" | wc -l | tr -d ' ')"
if [ "$listeners" = "2" ]; then
  pass "exactly two listeners in the app source, both accounted for"
else
  fail "$listeners listeners in the app source — this audit knows about two"
fi

# ── Rule 5, statically. An entitlement set that is exact by construction is a
# checkable claim; one arrived at by deletion or by accretion is not.
#
# The app carried none until iCloud sync, and traded that claim on purpose for
# exactly four (docs/keychain.md): its own identity, its team, its keychain
# group, and its iCloud key-value store. The Release build gets them from
# `make sign` and the embedded Developer ID profile, never from Xcode, so the
# project still sets none and a Debug build still carries none.
ENTITLEMENTS="$ROOT/apps/apple/Bastion.entitlements"
EXPECTED="com.apple.application-identifier com.apple.developer.team-identifier com.apple.developer.ubiquity-kvstore-identifier keychain-access-groups"
entitlement_keys() {
  plutil -convert json -o - - 2>/dev/null \
    | python3 -c 'import json,sys; print(" ".join(sorted(json.load(sys.stdin))))' 2>/dev/null
}
if grep -qn "CODE_SIGN_ENTITLEMENTS" "$ROOT/apps/apple/Bastion.xcodeproj/project.pbxproj"; then
  fail "the app target has a CODE_SIGN_ENTITLEMENTS setting — entitlements come from make sign only"
else
  pass "no entitlements file on the app target"
fi
declared="$([ -f "$ENTITLEMENTS" ] && entitlement_keys <"$ENTITLEMENTS" || true)"
if [ "$declared" = "$EXPECTED" ]; then
  pass "Bastion.entitlements holds exactly the four iCloud sync needs"
else
  fail "Bastion.entitlements holds '$declared', not exactly '$EXPECTED'"
fi
if [ -f "$APP/Contents/embedded.provisionprofile" ]; then
  signed="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | entitlement_keys || true)"
  if [ "$signed" = "$EXPECTED" ]; then
    pass "the signed build carries exactly those four"
  else
    fail "the signed build carries '$signed', not exactly '$EXPECTED'"
  fi
else
  signed="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | entitlement_keys || true)"
  # A development-signed Debug build carries `get-task-allow`, which Xcode
  # adds so a debugger can attach and which needs no profile. What it must not
  # carry is any of the four above: those are restricted, and without a
  # profile to validate them the system kills the app at launch.
  restricted=""
  for key in $signed; do
    case " $EXPECTED " in *" $key "*) restricted="$restricted $key" ;; esac
  done
  if [ -z "$restricted" ]; then
    pass "a build with no embedded profile carries none of them"
  else
    fail "a build with no embedded profile carries$restricted — it would be killed at launch"
  fi
fi

# ── The bridge holds no credential of its own, and the linker can prove it.
#
# It is handed a bearer token by whatever spawned it and forwards frames to
# loopback; it never opens the Keychain, and a build that started to would show
# up here as a new link against Security.framework. Cheaper and harder to fool
# than reading the source, which is the argument for every check in this file.
BRIDGE="$APP/Contents/Helpers/bastion-bridge"
if [ -x "$BRIDGE" ]; then
  if otool -L "$BRIDGE" | tail -n +2 | grep -q "Security.framework"; then
    fail "bastion-bridge links Security.framework — it should hold no credential"
  else
    pass "bastion-bridge does not link Security.framework"
  fi
else
  fail "no bastion-bridge at $BRIDGE"
fi

echo ""
echo "Runtime"

# Only ever the build under test, never a copy in /Applications: this script
# must not be able to take down the session someone is working in.
pkill -f "$BINARY" 2>/dev/null || true
sleep 1

# `-gatewayPort` goes in as a launch argument, so BASTION_PORT=8799 audits a
# build beside a Bastion someone is working in on 8720 — without which the
# build under test fails to bind, and every probe below quietly lands on the
# other copy and audits its code instead of this one's.
"$BINARY" -gatewayPort "$PORT" >/tmp/bastion-audit.log 2>&1 &
PID=$!
trap 'kill "$PID" 2>/dev/null || true' EXIT

for _ in $(seq 1 40); do
  nc -z 127.0.0.1 "$PORT" 2>/dev/null && break
  sleep 0.25
done

if ! kill -0 "$PID" 2>/dev/null; then
  fail "the app exited during startup — see /tmp/bastion-audit.log"
  echo ""
  exit 1
fi

# ── Rule 1, at runtime. `lsof` on this pid alone: what any other process is
# listening on is not this app's claim to make.
LISTENING="$(lsof -nP -iTCP -sTCP:LISTEN -a -p "$PID" 2>/dev/null | tail -n +2 || true)"
if [ -z "$LISTENING" ]; then
  # Most often another Bastion (the installed one) already holds the port, and
  # the probes below then answer from that copy.
  fail "the app is not listening at all (expected 127.0.0.1:$PORT; if another Bastion holds it, set BASTION_PORT to a free port)"
elif printf '%s\n' "$LISTENING" | grep -qE '(\*|0\.0\.0\.0):'; then
  fail "listening on a wildcard address:"
  printf '%s\n' "$LISTENING" | sed 's/^/          /'
else
  pass "listening only on loopback"
  printf '%s\n' "$LISTENING" | sed 's/^/          /'
fi

status() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@"; }
URL="http://127.0.0.1:$PORT/health"

# ── Rule 3. A page on evil.example can point its own name at 127.0.0.1, and the
# browser will then send that name as Host. That is the one thing it cannot
# forge, which is what makes this check the one that closes rebinding.
CODE="$(status -H 'Host: evil.example' "$URL")"
if [ "$CODE" = "403" ]; then
  pass "a foreign Host is refused (403)"
else
  fail "a foreign Host returned $CODE, expected 403"
fi

# ── Rule 2. A browser always sends Origin and a page cannot suppress it.
CODE="$(status -H 'Origin: https://evil.example' "$URL")"
if [ "$CODE" = "403" ]; then
  pass "a foreign Origin is refused (403)"
else
  fail "a foreign Origin returned $CODE, expected 403"
fi

# ── The order matters as much as the checks. A rebinding attempt must get the
# same answer whether or not it also guessed a token, so the Host and Origin
# refusals have to come BEFORE authentication — otherwise a 401 tells an
# attacker their Host was accepted.
CODE="$(status -H 'Host: evil.example' -H 'Authorization: Bearer definitely-not-a-token' "$URL")"
if [ "$CODE" = "403" ]; then
  pass "a foreign Host is refused before the token is looked at"
else
  fail "a foreign Host with a bad token returned $CODE, expected 403"
fi

# ── Rule 4.
CODE="$(status "$URL")"
if [ "$CODE" = "401" ]; then
  pass "no token is refused (401)"
else
  fail "an unauthenticated request returned $CODE, expected 401"
fi

CODE="$(status -H 'Authorization: Bearer definitely-not-a-token' "$URL")"
if [ "$CODE" = "401" ]; then
  pass "a wrong token is refused (401)"
else
  fail "a wrong token returned $CODE, expected 401"
fi

# ── Rule 6. A connection costs a thread before any header is read, so the
# gateway caps how many are in flight and puts a deadline on a request arriving.
# Asserted against the running build with no token — which is the point, since
# the attack needed none either. bash's /dev/tcp gives a socket that sends
# nothing, which is exactly the shape a stalled peer has. Numeric descriptors
# through eval because /usr/bin/bash is still 3.2 and has no {fd} allocation.
CAP="$(sed -n 's/.*static let maxConnections = \([0-9]*\).*/\1/p' "$ROOT/apps/apple/Bastion/Gateway.swift")"
if [ -n "$CAP" ]; then
  pass "the connection cap is $CAP in Gateway.swift"
else
  fail "Gateway.swift has no maxConnections"
  CAP=64
fi

HELD=0
for i in $(seq 1 "$CAP"); do
  fd=$((20 + i))
  eval "exec $fd<>/dev/tcp/127.0.0.1/$PORT" 2>/dev/null || break
  HELD=$((HELD + 1))
done
sleep 0.5
CODE="$(status "$URL")"
if [ "$HELD" -ne "$CAP" ]; then
  fail "could only hold $HELD of $CAP connections open"
elif [ "$CODE" = "503" ]; then
  pass "with $CAP idle connections held, the next is refused (503)"
else
  fail "with $CAP idle connections held, the next returned $CODE, expected 503"
fi
for i in $(seq 1 "$HELD"); do
  fd=$((20 + i))
  eval "exec $fd>&-"
done
sleep 1
CODE="$(status "$URL")"
if [ "$CODE" = "401" ]; then
  pass "and served again once they are released (401) — the slots came back"
else
  fail "after releasing the held connections a request returned $CODE, expected 401"
fi

# Half a header, then silence. The parser used to wait for the rest forever.
DEADLINE="$(sed -n 's/.*static let requestDeadline: TimeInterval = \([0-9]*\).*/\1/p' "$ROOT/apps/apple/Bastion/Gateway.swift")"
DEADLINE="${DEADLINE:-10}"
exec 19<>"/dev/tcp/127.0.0.1/$PORT"
printf 'GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n' >&19
STARTED=$(date +%s)
LINE=""
IFS= read -r -t $((DEADLINE + 5)) -u 19 LINE || true
TOOK=$(( $(date +%s) - STARTED ))
exec 19>&-
if printf '%s' "$LINE" | grep -q " 408 " && [ "$TOOK" -le $((DEADLINE + 2)) ]; then
  pass "a half-sent request is closed with 408 after ${TOOK}s (deadline ${DEADLINE}s)"
else
  fail "a half-sent request got '$(printf '%s' "$LINE" | tr -d '\r')' after ${TOOK}s, expected 408 within ${DEADLINE}s"
fi

# ── Rule 5, at runtime. profiles.json is the file that replaces the plaintext
# `.mcp.json` files in mgcrea-ai, so it is the one that must never hold a value
# for a variable the manifest marks secret.
SUPPORT="$HOME/Library/Application Support/io.mgcrea.bastion.debug"
PROFILES="$SUPPORT/profiles.json"
if [ -f "$PROFILES" ]; then
  LEAKED="$(node -e '
    const fs = require("node:fs");
    const manifest = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const secret = new Set(
      manifest.servers.flatMap((s) => s.env.filter((e) => e.secret).map((e) => e.name)),
    );
    const rows = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
    const found = [];
    for (const row of rows) {
      for (const key of Object.keys(row.values ?? {})) {
        if (secret.has(key)) found.push(`${row.name}/${row.server}: ${key}`);
      }
    }
    process.stdout.write(found.join("\n"));
  ' "$ROOT/servers.json" "$PROFILES")"
  if [ -n "$LEAKED" ]; then
    fail "profiles.json holds values for variables the manifest marks secret:"
    printf '%s\n' "$LEAKED" | sed 's/^/          /'
  else
    pass "profiles.json holds no secret values"
  fi
else
  pass "no profiles.json yet (nothing to leak)"
fi

# ── Rule 5, where it actually mattered. The `.mcp.json` files in mgcrea-ai held
# real credentials in plaintext, which is the problem Bastion was built to end,
# so "no secret in a file a client reads" is asserted against those files and
# not only against Bastion's own. Skipped when the tree is absent, which is the
# normal case in CI — this is a dogfooding check, not a build gate.
MCP_ROOT="${MCP_ROOT:-$HOME/Projects/mgcrea/mgcrea-ai}"
if [ -d "$MCP_ROOT" ]; then
  LEAKED="$(node -e '
    const fs = require("node:fs");
    const { join } = require("node:path");
    const manifest = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const secret = new Set(
      manifest.servers.flatMap((s) => s.env.filter((e) => e.secret).map((e) => e.name)),
    );
    const root = process.argv[2];
    const found = [];
    for (const dir of fs.readdirSync(root)) {
      const file = join(root, dir, ".mcp.json");
      if (!fs.existsSync(file)) continue;
      const document = JSON.parse(fs.readFileSync(file, "utf8"));
      const servers = document.mcpServers ?? document.servers ?? {};
      for (const [key, entry] of Object.entries(servers)) {
        for (const name of Object.keys(entry.env ?? {})) {
          if (secret.has(name)) found.push(`${dir}/.mcp.json ${key}: ${name}`);
        }
      }
    }
    process.stdout.write(found.join("\n"));
  ' "$ROOT/servers.json" "$MCP_ROOT")"
  if [ -n "$LEAKED" ]; then
    fail "a manifest-secret value is still in plaintext in an .mcp.json:"
    printf '%s\n' "$LEAKED" | sed 's/^/          /'
  else
    pass "no manifest-secret value in any .mcp.json under $MCP_ROOT"
  fi
fi

echo ""
if [ "$FAILURES" -gt 0 ]; then
  echo "$FAILURES check(s) failed."
  exit 1
fi
echo "All checks passed."

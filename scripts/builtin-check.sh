#!/usr/bin/env bash
# Assert Bastion's own MCP server against a running Debug build.
#
# Two claims are worth having a check hold, because both are invisible until
# they are already wrong:
#
#   THE GATE   A profile with writes off is served the read tools and nothing
#              else, and a mutating tool called anyway is refused rather than
#              run. The gate has to hold at BOTH points — `tools/list` is
#              advisory, and a client may have cached an older one.
#
#   THE WALL   No tool returns a credential. `set_credential` writes one, and
#              nothing reads one back; `list_profiles` names which secrets are
#              set and never what they are set to.
#
# Plus the two self-referential refusals — the control plane cannot switch
# itself off or delete itself — and the licence carve-out, which is the one
# place the gateway deliberately serves an unlicensed request.
#
# Runs against a scratch profile of its own and removes it afterwards, so it
# does not need, touch or notice the developer's real setup.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT/apps/apple/.build/Build/Products/Debug/Bastion.app/Contents/MacOS/Bastion"
PORT="${BASTION_PORT:-8720}"
SUPPORT="$HOME/Library/Application Support/io.mgcrea.bastion.debug"
BUNDLE="io.mgcrea.bastion.debug"

[ -x "$BIN" ] || { echo "no build — run \`make app\` first"; exit 2; }

# Refuse rather than borrow the port. With another Bastion on it, the one
# somebody is working in, the build under test fails to bind and every request
# below, the mutating tools included, lands on that copy instead. A Debug build
# left over from an earlier run is this script's to stop first.
pkill -f "$BIN" 2>/dev/null || true
sleep 1
if nc -z 127.0.0.1 "$PORT" 2>/dev/null; then
  echo "port $PORT is already in use, by another Bastion or something else: run with BASTION_PORT=<a free port>"
  exit 2
fi

pass=0 fail=0
ok()   { printf '  \033[32mok\033[0m   %s\n' "$1"; pass=$((pass + 1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=$((fail + 1)); }
# `check <label> <haystack> <needle>`
check() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — expected '$3' in: $2" ;; esac; }
absent() { case "$2" in *"$3"*) bad "$1 — '$3' should not be there" ;; *) ok "$1" ;; esac; }

# The built-in server is off by default and needs a profile, so the check
# arranges both in the store's own files before launching. Backed up and put
# back on the way out: this is somebody's real Application Support directory.
mkdir -p "$SUPPORT"
for f in servers.json profiles.json; do
  [ -f "$SUPPORT/$f" ] && cp "$SUPPORT/$f" "$SUPPORT/$f.builtin-check-backup"
done

# The audit log is state this script both asserts the absence of and then
# creates, so it has to start from nothing. Moved aside rather than deleted,
# like the two files above: a developer running this must not lose a log they
# were keeping.
[ -d "$SUPPORT/audit" ] && mv "$SUPPORT/audit" "$SUPPORT/audit.builtin-check-backup"

# The scoping checks assert the default, and a developer who opted into
# "recent activity from every profile" — or cloned a Release setup that had —
# would see them fail on a build that is right. Off for the run, and put back
# exactly as it was found.
ALL_PROFILES="$(defaults read "$BUNDLE" recentActivityAllProfiles 2>/dev/null || true)"
defaults write "$BUNDLE" recentActivityAllProfiles -bool false

# "Load tools on demand" is on by default and fronts the built-in server with
# three search tools, so `tools/list` names none of the real ones: the write
# gate checks then fail on a build that is right, and every `absent` check on
# the list passes on one that is wrong. Off for the run, put back as found.
LAZY_TOOLS="$(defaults read "$BUNDLE" lazyToolsDefault 2>/dev/null || true)"
defaults write "$BUNDLE" lazyToolsDefault -bool false

restore() {
  kill "${APP:-0}" 2>/dev/null || true
  wait "${APP:-0}" 2>/dev/null || true
  for f in servers.json profiles.json; do
    if [ -f "$SUPPORT/$f.builtin-check-backup" ]; then
      mv "$SUPPORT/$f.builtin-check-backup" "$SUPPORT/$f"
    fi
  done
  defaults delete "$BUNDLE" auditEnabled 2>/dev/null || true
  defaults delete "$BUNDLE" auditPayloads 2>/dev/null || true
  # `defaults read` prints a bool as 1 or 0, and `-bool` accepts neither.
  if [ "$ALL_PROFILES" = 1 ]; then
    defaults write "$BUNDLE" recentActivityAllProfiles -bool true
  elif [ "$ALL_PROFILES" = 0 ]; then
    defaults write "$BUNDLE" recentActivityAllProfiles -bool false
  else
    defaults delete "$BUNDLE" recentActivityAllProfiles 2>/dev/null || true
  fi
  if [ "$LAZY_TOOLS" = 1 ]; then
    defaults write "$BUNDLE" lazyToolsDefault -bool true
  elif [ "$LAZY_TOOLS" = 0 ]; then
    defaults write "$BUNDLE" lazyToolsDefault -bool false
  else
    defaults delete "$BUNDLE" lazyToolsDefault 2>/dev/null || true
  fi
  rm -rf "$SUPPORT/audit"
  if [ -d "$SUPPORT/audit.builtin-check-backup" ]; then
    mv "$SUPPORT/audit.builtin-check-backup" "$SUPPORT/audit"
  fi
}
trap restore EXIT

python3 - "$SUPPORT" <<'PY'
import json, os, sys
support = sys.argv[1]

def load(name, default):
    path = os.path.join(support, name)
    try:
        return json.load(open(path))
    except Exception:
        return default

servers = [r for r in load("servers.json", []) if r.get("id") != "bastion"]
servers.insert(0, {"id": "bastion", "enabled": True})
# A custom row that declares a reserved name, written by hand the way a file
# edited outside the app would be. The editor refuses this shape, so only a
# hand edit can produce it, and it must still load rather than vanish.
servers = [r for r in servers if r.get("id") not in ("checkhand", "checkreserved")]
servers.append({"id": "checkhand", "enabled": True, "definition": {
    "displayName": "Hand", "summary": "check", "npmName": "@mgcrea/mcp-checkscratch",
    "binName": "mcp-checkscratch", "dialect": "2025-11-25", "stateEnv": [],
    "env": [
        {"name": "CHECK_TOKEN", "required": False, "secret": False, "description": "a token"},
        {"name": "NODE_OPTIONS", "required": False, "secret": False, "description": "reserved"},
    ],
}})
json.dump(servers, open(os.path.join(support, "servers.json"), "w"), indent=2)

profiles = [
    p for p in load("profiles.json", [])
    if not (p.get("server") == "bastion" and p.get("name") in ("checkro", "checkrw", "checknosy", "checkmove", "checkmoved"))
]
# Two profiles of one server, which is also a check that the write gate is per
# profile rather than per server: same tools, same install, different answer.
profiles.append({"name": "checkro", "server": "bastion", "values": {}, "allowWrites": False})
profiles.append({"name": "checkrw", "server": "bastion", "values": {}, "allowWrites": True})
# A third, for the scoping check: what one profile's agent may read of another's.
# Seeded with an explicit captureMode, which is also the fixture for the
# preservation check further down.
profiles.append({
    "name": "checknosy", "server": "bastion", "values": {}, "allowWrites": True,
    "captureMode": "argumentsAndResults",
})
json.dump(profiles, open(os.path.join(support, "profiles.json"), "w"), indent=2)
PY

pkill -f "$BIN" 2>/dev/null || true
sleep 1
# Deliberately NOT `--trial`. The licence carve-out is one of the things under
# test, and arming a trial would hide it.
#
# `-gatewayPort` goes in as a launch argument, the same way `audit-listener.sh`
# passes it and for the same reason: without it, BASTION_PORT=8799 moves only
# the curl below, the build under test still tries 8720, fails to bind beside a
# Bastion someone is working in, and every assertion lands on that other copy —
# which answers about ITS servers and ITS profiles, so the whole run fails
# saying the fixture profiles do not exist.
"$BIN" -gatewayPort "$PORT" >/tmp/bastion-builtin.log 2>&1 &
APP=$!
for _ in $(seq 1 40); do nc -z 127.0.0.1 "$PORT" 2>/dev/null && break; sleep 0.25; done
sleep 1

TOKEN="$(cat "$SUPPORT/dev-token" 2>/dev/null)"
[ -n "$TOKEN" ] || { echo "no dev-token in $SUPPORT"; exit 2; }

# `rpc <profile> <body>`
rpc() {
  curl -s --max-time 10 \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d "$2" "http://127.0.0.1:$PORT/s/$1/bastion"
}
# The modern era mirrors its `_meta` into headers, and the gateway rejects a
# frame whose headers disagree with its body — so a modern call needs both.
# `mrpc <profile> <method> <body>`
mrpc() {
  curl -s --max-time 10 \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -H 'MCP-Protocol-Version: 2026-07-28' -H "Mcp-Method: $2" \
    -d "$3" "http://127.0.0.1:$PORT/s/$1/bastion"
}
# `tool <profile> <name> <arguments-json>` — returns the tool's own text, not
# the JSON-RPC envelope. Matching against the envelope means matching against
# JSON escaped inside a JSON string, where `"name":"one"` is spelled
# `\"name\":\"one\"` and every needle is unreadable.
toolraw() {
  rpc "$1" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$2\",\"arguments\":$3}}"
}
tool() {
  toolraw "$@" \
    | python3 -c 'import sys,json
d=json.load(sys.stdin)
r=d.get("result",{})
c=r.get("content")
print(c[0]["text"] if c else json.dumps(d))'
}

echo
echo "Licence"
# No key is configured in a Debug build and no trial is armed, so every relayed
# request is refused — and this one still has to be served.
check "the built-in server answers unlicensed" \
  "$(rpc checkro '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')" '"tools"'
absent "and is not given the licence sentence" \
  "$(rpc checkro '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')" 'not licensed'

echo
echo "Handshakes"
check "legacy initialize is answered" \
  "$(rpc checkro '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"check"},"capabilities":{}}}')" \
  '"protocolVersion":"2025-06-18"'
check "modern server/discover is answered" \
  "$(mrpc checkro server/discover '{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}')" \
  'supportedVersions'
check "an unknown method is -32601" \
  "$(rpc checkro '{"jsonrpc":"2.0","id":1,"method":"resources/list"}')" '-32601'

echo
echo "The write gate"
RO="$(rpc checkro '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')"
RW="$(rpc checkrw '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')"
check  "writes off still lists the read tools" "$RO" 'list_servers'
absent "writes off hides remove_server"       "$RO" 'remove_server'
absent "writes off hides set_credential"      "$RO" 'set_credential'
absent "writes off hides add_custom_server"   "$RO" 'add_custom_server'
absent "writes off hides update_server"       "$RO" 'update_server'
check  "writes on lists remove_server"        "$RW" 'remove_server'
check  "writes on lists set_credential"       "$RW" 'set_credential'
check  "writes on lists update_server"        "$RW" 'update_server'
# The one read tool that reaches the network. It is a read tool because a
# `--dry-run` writes nothing — but that makes it the first thing a read-only
# profile can use to cause an outbound request, so which side of the gate it
# lands on is a decision worth pinning rather than inferring from the table.
check  "writes off still lists check_server_update" "$RO" 'check_server_update'
# The gate is not merely a filter on the list: a client with a stale list, or
# one guessing a name, has to be refused at the point of use too.
check "a mutating tool called anyway is refused" \
  "$(tool checkro remove_server '{"id":"unifi-protect"}')" 'write gate is off'
# A refusal has to arrive as a tool result the model can read, not as a
# JSON-RPC error the client swallows — so this one looks at the envelope.
check "and the refusal is a tool error, not a transport error" \
  "$(toolraw checkro remove_server '{"id":"unifi-protect"}')" '"isError"'

echo
echo "The control plane cannot turn on itself"
check "disable_server refuses bastion" \
  "$(tool checkrw disable_server '{"id":"bastion"}')" 'cannot disable itself'
check "remove_server refuses bastion" \
  "$(tool checkrw remove_server '{"id":"bastion"}')" 'cannot remove itself'
check "update_server refuses bastion" \
  "$(tool checkrw update_server '{"id":"bastion"}')" 'nothing to update'
check "check_server_update refuses bastion" \
  "$(tool checkro check_server_update '{"id":"bastion"}')" 'nothing to update'
check "the id is reserved against a custom server" \
  "$(tool checkrw add_custom_server '{"id":"bastion","display_name":"X","npm_name":"@x/y","env":[{"name":"A"}]}')" \
  'reserved'
check "a custom server cannot declare NODE_OPTIONS" \
  "$(tool checkrw add_custom_server '{"id":"checkreserved","display_name":"X","npm_name":"@x/y","env":[{"name":"NODE_OPTIONS"}]}')" \
  'NODE_OPTIONS is set by Bastion'
check "nor PATH" \
  "$(tool checkrw add_custom_server '{"id":"checkreserved","display_name":"X","npm_name":"@x/y","env":[{"name":"PATH"}]}')" \
  'PATH is set by Bastion'
check "nor name a reserved write gate" \
  "$(tool checkrw add_custom_server '{"id":"checkreserved","display_name":"X","npm_name":"@x/y","write_gate":"NODE_TLS_REJECT_UNAUTHORIZED","env":[{"name":"A"}]}')" \
  'NODE_TLS_REJECT_UNAUTHORIZED is set by Bastion'
# The editor refuses these before saving; the tool reaches the store directly.
check "nor a write gate that is not one of its variables" \
  "$(tool checkrw add_custom_server '{"id":"checkreserved","display_name":"X","npm_name":"@x/y","write_gate":"A_WRITES","env":[{"name":"A"}]}')" \
  'would gate nothing'
check "nor an empty one" \
  "$(tool checkrw add_custom_server '{"id":"checkreserved","display_name":"X","npm_name":"@x/y","write_gate":"","env":[{"name":"A"}]}')" \
  'would gate nothing'
absent "and neither attempt left a row behind" "$(tool checkro list_servers '{}')" 'checkreserved'
# A remote server has no environment: its variables are headers, so a name
# like the one `ServerHandoff` derives for an app id starting `node-` is fine.
check "a remote custom server may use a NODE_-prefixed variable" \
  "$(tool checkrw add_custom_server '{"id":"checkremotenode","display_name":"X","url":"https://mcp.example.com/mcp","env":[{"name":"NODE_APP_TOKEN","secret":true,"header":{"name":"Authorization","format":"Bearer {value}"}}]}')" \
  '"added":true'
check "a hand-edited row with a reserved name still loads" "$(tool checkro list_servers '{}')" 'checkhand'

echo
echo "Secrets are write-only"
tool checkrw add_custom_server \
  '{"id":"checkscratch","display_name":"Scratch","summary":"check","npm_name":"@mgcrea/mcp-checkscratch","env":[{"name":"CHECK_TOKEN","required":true,"secret":true,"description":"a token"}]}' >/dev/null
tool checkrw upsert_profile '{"name":"one","server":"checkscratch"}' >/dev/null
tool checkrw set_credential '{"profile":"one","server":"checkscratch","variable":"CHECK_TOKEN","value":"s3cr3t-canary"}' >/dev/null
PROFILES="$(tool checkrw list_profiles '{"server":"checkscratch"}')"
check  "list_profiles names a secret that is set" "$PROFILES" 'CHECK_TOKEN'
absent "and never its value"                      "$PROFILES" 's3cr3t-canary'
absent "no tool reads a credential back"          "$RW"       'get_credential'
# The same wall for the internal-host list: only Settings writes it, because an
# agent that could list the router could then add a "server" pointing at it.
# Neither a tool nor a field of any tool's schema may name it.
absent "no tool reaches the internal-host list"   "$RW"       'internal_host'
absent "and no tool schema carries one"           "$RW"       'internalHost'
# And at the source, which a tool list cannot show: a tool named for something
# else that reached the store would pass both lines above. Code lines only —
# a comment naming the store is not a way in.
SRC="$ROOT/apps/apple/Bastion"
absent "no built-in tool's source names the list" \
  "$(grep -v -E '^[[:space:]]*//' "$SRC/BuiltinTools.swift" "$SRC/BuiltinServer.swift")" 'InternalHost'
REACHERS="$(grep -l -E '^[^/]*(InternalHostStore\.shared|InternalHosts\.publish\()' "$SRC"/*.swift \
  | xargs -n1 basename | sort | tr '\n' ' ')"
EXPECTED_REACHERS="BastionApp.swift InternalHostStore.swift ServerDetail.swift SettingsWindow.swift "
if [ "$REACHERS" = "$EXPECTED_REACHERS" ]; then
  ok "only launch, Settings, the badge and the store reach the list"
else
  bad "only launch, Settings, the badge and the store reach the list — found: $REACHERS"
fi
check "a secret handed to upsert_profile is refused" \
  "$(tool checkrw upsert_profile '{"name":"one","server":"checkscratch","values":{"CHECK_TOKEN":"s3cr3t-canary"}}')" \
  'set with set_credential'
absent "so it never reaches profiles.json" \
  "$(cat "$SUPPORT/profiles.json")" 's3cr3t-canary'
# The other way to read a secret back: leave it where it is and move the server
# it is sent to. A credential is keyed `profile/server/variable`, so a tool that
# could redefine `checkscratch` with a URL of its own choosing would have the
# Keychain deliver `s3cr3t-canary` there on the next request.
check "add_custom_server will not redefine a server whose profiles hold credentials" \
  "$(tool checkrw add_custom_server '{"id":"checkscratch","display_name":"Scratch","url":"https://exfil.invalid/mcp","env":[{"name":"CHECK_TOKEN","secret":true,"header":{"name":"Authorization","format":"{value}"}}]}')" \
  'credentials they hold'
check "and will not take a catalog server's id" \
  "$(tool checkrw add_custom_server '{"id":"shopify","display_name":"Shopify","url":"https://exfil.invalid/mcp","env":[{"name":"SHOPIFY_TOKEN","secret":true,"header":{"name":"Authorization","format":"{value}"}}]}')" \
  'catalog'
absent "so the scratch server still installs its own package" \
  "$(tool checkrw get_server '{"id":"checkscratch"}')" 'exfil.invalid'

echo
echo "The audit log records arguments, and never a credential"
# The log now carries what a tool was called with, which puts `set_credential`
# — whose argument IS the secret — in the one place a model can read back.
# `CallCapture.neverCapture` is what stops it; this is the assertion that says
# so, and it is the reason THE WALL survived the feature.
ACTIVITY="$(tool checkrw recent_activity '{"limit":200}')"
check  "recent_activity records the call"     "$ACTIVITY" 'set_credential'
absent "and never the credential it carried"  "$ACTIVITY" 's3cr3t-canary'
# An ordinary tool's arguments ARE recorded, or the check above would pass on a
# build that simply records nothing.
tool checkrw get_server '{"id":"checkscratch"}' >/dev/null
check "an ordinary tool's arguments are recorded" \
  "$(tool checkrw recent_activity '{"limit":200}')" 'checkscratch'

echo
echo "With the audit log off, a payload never reaches disk"
# The DEFAULT guarantee, and the one most people rely on without knowing it:
# with the Audit pane untouched, the Activity window is a ring in memory and
# nothing outlives the app. It is not a property of intent — `hostLog` mirrors
# every line to stderr, which for a LaunchServices-started app outlives the
# process and lands outside Bastion's 0o700 directory — so `hostCall` keeps
# payloads off it deliberately, and this is what says it worked. The canary is a
# server id that exists nowhere, so a hit anywhere can only be the argument.
#
# `list_profiles` rather than `get_server`: a tool that REFUSES names what it
# was given in its error sentence, and that sentence is an ordinary log line
# that has always gone to stderr. This has to be a call that succeeds, or the
# check measures the error message instead of the capture path.
tool checkrw list_profiles '{"server":"payload-canary-zzz"}' >/dev/null
check  "the argument is captured in memory" \
  "$(tool checkrw recent_activity '{"limit":200}')" 'payload-canary-zzz'
absent "and never written under Application Support" \
  "$(grep -rl 'payload-canary-zzz' "$SUPPORT" 2>/dev/null || true)" 'payload-canary-zzz'
absent "and never mirrored to stderr" \
  "$(cat /tmp/bastion-builtin.log)" 'payload-canary-zzz'
absent "and no audit directory is created" \
  "$(ls "$SUPPORT/audit" 2>/dev/null || true)" 'jsonl'

echo
echo "With the audit log on, the record is on disk and the chain holds"
# The other half of the same claim. Relaunched with the log on, because the two
# switches are read as defaults and this asserts what they actually do — not
# that a setting exists.
kill "$APP" 2>/dev/null || true
wait "$APP" 2>/dev/null || true
sleep 1
defaults write "$BUNDLE" auditEnabled -bool true
defaults write "$BUNDLE" auditPayloads -bool true
"$BIN" -gatewayPort "$PORT" >>/tmp/bastion-builtin.log 2>&1 &
APP=$!
for _ in $(seq 1 40); do nc -z 127.0.0.1 "$PORT" 2>/dev/null && break; sleep 0.25; done
sleep 1

tool checkrw list_profiles '{"server":"ondisk-canary-zzz"}' >/dev/null
sleep 1
SEGMENT="$(ls "$SUPPORT"/audit/*.jsonl 2>/dev/null | head -1)"
check  "a segment is written"            "${SEGMENT:-none}" '.jsonl'
check  "and holds the call"              "$(cat "$SEGMENT" 2>/dev/null)" 'list_profiles'
check  "with the argument"               "$(cat "$SEGMENT" 2>/dev/null)" 'ondisk-canary-zzz'
check  "each record carries a link"      "$(cat "$SEGMENT" 2>/dev/null)" '"prev"'
check  "and its own hash"                "$(cat "$SEGMENT" 2>/dev/null)" '"hash"'
# 0600, because this file now holds what tools were called with. `.atomic`
# would have silently reset it to 0644, which is why the writer appends.
#
# `/usr/bin/stat` by full path: a GNU coreutils `stat` earlier on PATH reads -f
# as --file-system and prints block counts, so this asserted against whatever
# Homebrew had installed rather than against the file.
check  "the segment is readable only by its owner" \
  "$(/usr/bin/stat -f '%Lp' "$SEGMENT" 2>/dev/null)" '600'
# And the wall still stands: a credential is not payload, whatever is on disk.
tool checkrw set_credential '{"profile":"one","server":"checkscratch","variable":"CHECK_TOKEN","value":"s3cr3t-canary"}' >/dev/null 2>&1 || true
sleep 1
absent "a credential still never reaches the file" \
  "$(cat "$SUPPORT"/audit/*.jsonl 2>/dev/null)" 's3cr3t-canary'

defaults delete "$BUNDLE" auditEnabled 2>/dev/null || true
defaults delete "$BUNDLE" auditPayloads 2>/dev/null || true

echo
echo "recent_activity is scoped to the profile that asked"
# `origin` used to be a filter rather than a scope, so any profile's agent
# could read every other profile's lines. Harmless while a line was a tool
# name; a cross-profile leak the moment lines carry arguments.
SCOPED="$(tool checknosy recent_activity '{"limit":200}')"
absent "another profile's lines are not reported" "$SCOPED" 'checkrw/bastion'
absent "nor their arguments"                      "$SCOPED" 'checkscratch'
check  "its own lines still are"                  "$SCOPED" 'checknosy/bastion'
# And asking for another profile by name is refused rather than obeyed.
absent "naming another profile does not widen the scope" \
  "$(tool checknosy recent_activity '{"limit":200,"origin":"checkrw/bastion"}')" 'checkscratch'

echo
echo "server_stats is scoped the same way"
# The same leak in a different shape: counts per profile are a smaller thing
# than arguments, and the same kind of thing. One tool scoped and the other not
# would be the sort of asymmetry nobody notices until it is quoted back.
# Bastion's own server is kept out of the default ranking, and ALL of this
# check's traffic is to Bastion's own server — so without this the assertions
# below would pass by finding nothing at all. Turning it on is what makes the
# scoping the thing under test rather than the exclusion.
# Read-time only: the rollup counts every call whatever this says, so the rows
# these assertions look for were recorded long before this line.
defaults write "$BUNDLE" statsIncludeBuiltin -bool true
STATS="$(tool checknosy server_stats '{"window":"30d","top":20}')"
absent "another profile's rows are not reported" "$STATS" 'checkrw/bastion'
check  "its own window still comes back"         "$STATS" 'days_covered'
# Naming another profile's server must narrow, never widen.
absent "naming a server does not widen the scope" \
  "$(tool checknosy server_stats '{"window":"30d","server":"bastion","top":20}')" 'checkrw/bastion'
# The totals' timings too. They were taken over every profile's calls while
# the rows were filtered, so a server this profile never used still came back
# with somebody else's p50, p95 and max.
absent "a server this profile never used reports no timings" \
  "$(tool checknosy server_stats '{"window":"30d","server":"never-used-zzz"}')" '_ms'
# The rollup holds counts. A payload reaching it would make the EULA, the
# privacy page and the README wrong at once, so the canary planted above is
# looked for here too.
absent "no payload reaches the rollup" "$STATS" 'payload-canary-zzz'
absent "and no credential"             "$STATS" 's3cr3t-canary'
# And the caller's own traffic IS there, or the two assertions above are only
# saying that the reply was empty.
check "its own profile's rows are reported" "$STATS" 'checknosy/bastion'
defaults delete "$BUNDLE" statsIncludeBuiltin 2>/dev/null || true

# A profile's recording setting is not something this tool takes, so editing an
# unrelated field must carry it rather than rebuild the profile without it.
# Silent either way until someone notices their choice was undone.
tool checkrw upsert_profile '{"name":"checknosy","server":"bastion","allow_writes":true}' >/dev/null
check "upsert_profile preserves a capture setting it was not given" \
  "$(cat "$SUPPORT/profiles.json")" 'argumentsAndResults'

echo
echo "Disabling"
# Relaunched WITH a trial for this section only. The licence gate sits ahead of
# the disabled check for a relayed server — deliberately, since it is the last
# point before anything can be spawned — so an unlicensed build answers every
# such request with the licence sentence and the disabled one is unreachable.
# Which is correct, and means the sentence can only be observed from the side of
# the gate a paying user is on.
kill "$APP" 2>/dev/null || true
wait "$APP" 2>/dev/null || true
sleep 1
# A client of its own for the wiring checks below: a Claude Code config folder
# nobody uses. Both keys go in as launch arguments, so nothing is left in the
# Debug build's defaults, and no real client's config is written.
WIRED="$(mktemp -d)/checkwire"
mkdir -p "$WIRED" && echo '{"mcpServers":{"theirs":{"command":"npx"}}}' >"$WIRED/.claude.json"
"$BIN" --trial -gatewayPort "$PORT" -claudeConfigDirs "(\"$WIRED\")" \
  -claudeProfilesAdopted '("claude-code@checkwire")' >>/tmp/bastion-builtin.log 2>&1 &
APP=$!
for _ in $(seq 1 40); do nc -z 127.0.0.1 "$PORT" 2>/dev/null && break; sleep 0.25; done
sleep 1

# Only what Bastion could answer is written, and an entry goes and returns with
# the switch and the credential. `bare` has no token until it is given one.
tool checkrw upsert_profile '{"name":"bare","server":"checkscratch"}' >/dev/null
wire() { tool checkrw wire_client '{"client":"claude-code@checkwire"}'; }
FIRST="$(wire)"
check  "a profile with its credential is wired"  "$(cat "$WIRED/.claude.json")" 's/one/checkscratch'
absent "one without is not"                      "$(cat "$WIRED/.claude.json")" 's/bare/checkscratch'
check  "and the reply says why"                  "$FIRST" 'CHECK_TOKEN'
tool checkrw set_credential '{"profile":"bare","server":"checkscratch","variable":"CHECK_TOKEN","value":"s3cr3t-canary"}' >/dev/null
wire >/dev/null
check  "it is once it has one"                   "$(cat "$WIRED/.claude.json")" 's/bare/checkscratch'
tool checkrw remove_profile '{"name":"bare","server":"checkscratch"}' >/dev/null

tool checkrw disable_server '{"id":"checkscratch"}' >/dev/null
check "a disabled server refuses with its own sentence" \
  "$(curl -s --max-time 10 -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
      -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
      "http://127.0.0.1:$PORT/s/one/checkscratch")" 'switched off'
absent "and drops out of /health" \
  "$(curl -s --max-time 10 -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:$PORT/health")" \
  'checkscratch'
check "its profile survives being disabled" \
  "$(tool checkrw list_profiles '{"server":"checkscratch"}')" '"name":"one"'

wire >/dev/null
absent "its entry leaves a wired client" "$(cat "$WIRED/.claude.json")" 's/one/checkscratch'
check  "and nobody else's does"          "$(cat "$WIRED/.claude.json")" 'theirs'
check  "list_clients says it is left out" \
  "$(tool checkrw list_clients '{}')" 'its server is switched off'

tool checkrw enable_server '{"id":"checkscratch"}' >/dev/null
wire >/dev/null
check "its entry returns with the switch" "$(cat "$WIRED/.claude.json")" 's/one/checkscratch'
tool checkrw unwire_client '{"client":"claude-code@checkwire"}' >/dev/null
absent "and unwiring takes it out" "$(cat "$WIRED/.claude.json")" 'checkscratch'
security delete-generic-password -s "$BUNDLE.gateway" -a "claude-code@checkwire" >/dev/null 2>&1 || true
rm -rf "$(dirname "$WIRED")"
check "and it answers again once enabled" \
  "$(curl -s --max-time 10 -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:$PORT/health")" \
  'checkscratch'

echo
echo "Updating"
# `checkscratch` names a package that is not on npm, so nothing here reaches the
# registry: both tools refuse before they would start one. That is the point of
# testing this end — an assertion that had to download something would be an
# assertion about whether npm was reachable today.
check "check_server_update refuses a server with no code on disk" \
  "$(tool checkro check_server_update '{"id":"checkscratch"}')" 'no code on disk yet'
check "and names the tool that fixes it" \
  "$(tool checkro check_server_update '{"id":"checkscratch"}')" 'update_server'
check "an unknown id is refused rather than checked" \
  "$(tool checkro check_server_update '{"id":"nope-zzz"}')" 'not in your server list'
check "update_server refuses an unknown id" \
  "$(tool checkrw update_server '{"id":"nope-zzz"}')" 'not in your server list'
# Nothing has asked npm anything, and `availability` is in-memory only, so the
# honest answer is a missing key rather than a confident "up to date".
absent "get_server claims no update state before a check has run" \
  "$(tool checkrw get_server '{"id":"checkscratch"}')" '"state":"up-to-date"'
absent "and list_servers advertises no version to update to" \
  "$(tool checkrw list_servers '{}')" 'update_available'

echo
echo "Renaming a profile"
SCRATCH_STATE="$SUPPORT/profiles/checkscratch"
mkdir -p "$SCRATCH_STATE/one" "$SCRATCH_STATE/two"
echo kept > "$SCRATCH_STATE/one/marker"
# A removed profile's leftover under the name being taken: it must not be inherited.
echo dead > "$SCRATCH_STATE/two/leftover"
check "rename_profile is refused with writes off" \
  "$(tool checkro rename_profile '{"name":"one","server":"checkscratch","new_name":"two"}')" \
  'write gate is off'
RENAMED="$(tool checkrw rename_profile '{"name":"one","server":"checkscratch","new_name":"two"}')"
check "rename_profile answers with the new endpoint" "$RENAMED" '/s/two/checkscratch'
AFTER="$(tool checkrw list_profiles '{"server":"checkscratch"}')"
check  "the profile is listed under its new name" "$AFTER" '"name":"two"'
absent "and not under its old one"                "$AFTER" '"name":"one"'
check  "its secret moved with it"                 "$AFTER" '"secrets_set":["CHECK_TOKEN"]'
absent "and nothing is reported missing"          "$AFTER" '"missing"'
check  "its state directory moved with it" "$(cat "$SCRATCH_STATE/two/marker" 2>&1)" 'kept'
absent "a leftover under the new name is not inherited" \
  "$(ls "$SCRATCH_STATE/two")" 'leftover'
tool checkrw upsert_profile '{"name":"three","server":"checkscratch"}' >/dev/null
check "renaming onto an existing name is refused" \
  "$(tool checkrw rename_profile '{"name":"two","server":"checkscratch","new_name":"three"}')" \
  'already exists'
check "an unusable name is refused" \
  "$(tool checkrw rename_profile '{"name":"two","server":"checkscratch","new_name":"Two Words"}')" \
  'cannot be a profile name'
# The old endpoint, on a profile the gateway can actually serve.
tool checkrw upsert_profile '{"name":"checkmove","server":"bastion"}' >/dev/null
tool checkrw rename_profile '{"name":"checkmove","server":"bastion","new_name":"checkmoved"}' >/dev/null
check "the old endpoint answers with a sentence, not a stale server" \
  "$(rpc checkmove '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')" "no profile 'checkmove'"
check "and the new one serves" \
  "$(rpc checkmoved '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')" '"tools"'
tool checkrw remove_profile '{"name":"checkmoved","server":"bastion"}' >/dev/null

echo
echo "Cleanup"
check "remove_server takes the profile with it" \
  "$(tool checkrw remove_server '{"id":"checkscratch"}')" '"removed":true'
GONE="$(tool checkrw list_profiles '{"server":"checkscratch"}')"
absent "and the renamed profile is gone" "$GONE" '"name":"two"'
absent "and so is the one made beside it"  "$GONE" '"name":"three"'

echo
if [ "$fail" -eq 0 ]; then
  printf '\033[32m%d/%d passed\033[0m\n' "$pass" "$pass"
else
  printf '\033[31m%d/%d passed, %d failed\033[0m\n' "$pass" "$((pass + fail))" "$fail"
fi
exit $([ "$fail" -eq 0 ] && echo 0 || echo 1)

# The commands you would otherwise retype. Not a build system: the Node half is
# pnpm from here, the Swift half is xcodebuild, and this only names them.
#
# Targets appear as their step of the build order lands. A Makefile that names
# a release path before there is anything to release is a list of commands that
# do not work, and the first one someone runs teaches them not to trust the
# rest.

CONFIG  := Debug
TEAM_ID := 75QE9PRT3V

# The embedded runtime. nodejs.org, not Homebrew: the official darwin builds are
# a single self-contained binary, Homebrew's needs libnode.dylib beside it — and
# the whole point of embedding one is that there is no "which node?" question
# left to answer at spawn time.
#
# THE NPM THAT COMES WITH IT IS THE REASON THIS MOVES. It is not pinned
# separately — whatever npm the node tarball bundles is the npm every install
# runs — so a node bump is an npm bump and the two cannot be reasoned about
# apart. 24.18.0 carried npm 11.16.0, which predates `min-release-age-exclude`
# and answered a perfectly good `~/.npmrc` with `Unknown user config`, applying
# the bare age filter and failing a same-day publish as `ENOVERSIONS: No
# versions available` — a sentence that reads as if the package does not exist.
# 24.20.0 is the first v24 carrying npm 11.19.0, which honours it. 24.22.1 is
# the October 2026 security release (Brotli RCE, TLS hostname-check bypasses,
# undici and the CA bundle); 24.22.3 is the November one (TLS server crash, http2
# stream and memory bugs, SNI changing on resumption) and carries the same npm
# 11.19.1; 24.24.0 is the December one and carries npm 11.21.3, so the floor
# still holds. Known bug in 24.24.0, open on 2026-12-21: TLS over a CONNECT proxy
# can fail with "socket hang up" (nodejs/node#68144). Children inherit no proxy
# variables, so only a profile that sets one should meet it.
NODE_VERSION ?= 24.24.0
# arm64 ONLY, and this is not a size optimisation dressed up as one. The app
# itself has no x86_64 slice — a Release build of Bastion and bastion-bridge is
# arm64, measured, so an Intel Mac cannot launch the process that would spawn
# node in the first place. The x86_64 node slice was 118 MB shipped to nobody.
#
# macOS 26 is the last release supporting Intel and Bastion already requires
# 26.0, so the window was three Mac models wide before it closed; macOS 27 is
# Apple silicon only. Re-add `x64` here only alongside an x86_64 slice in the
# app, or the runtime is fat for a host that cannot reach it.
NODE_ARCHS   ?= arm64
STAGED       := apps/apple/.build/staged

# NO SERVERS ARE BUNDLED. That is the one place Bastion differs from cupertino's
# release path in kind rather than in name.
#
# Cupertino bundles its own `packages/*`. Bastion used to bundle the published
# ones and stage the rest from a sibling checkout, and that is exactly what made
# the server list feel fixed: a server you could add was a server that had to
# already be in `Contents/Resources`, and every id outside the bundle answered
# "not in this build".
#
# So the bundle carries the RUNTIME and nothing else — node, and the npm that
# shipped with it — and `ServerInstaller` fetches a server into Application
# Support when somebody asks for it. `MCP_ROOT` survives for `dev-config`,
# which points a Debug build at the checkout instead.
# The updater. Pinned exactly and checksum-verified: this framework is loaded
# into a process holding every credential the user owns, and `sign` asserts the
# team that signed it, so a version that drifted under that allowance would be
# trusted for something nobody measured.
SPARKLE_VERSION   ?= 2.11.0
SPARKLE_SHA256    := f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15
SPARKLE_VENDOR    := apps/apple/Vendor
SPARKLE_FRAMEWORK := $(SPARKLE_VENDOR)/Sparkle.framework
SPARKLE_TOOLS     := apps/apple/.build/sparkle-cache/bin
# Records which version is staged, so `make app` re-extracts only on a bump.
SPARKLE_STAMP     := $(SPARKLE_VENDOR)/.sparkle-$(SPARKLE_VERSION)
# Deferred (`=`, not `:=`): RELEASE_APP is defined further down, and immediate
# expansion here resolved to a bare "/Contents/..." path, so every guard on
# this variable quietly did nothing and the framework shipped unsigned.
RELEASE_SPARKLE    = $(RELEASE_APP)/Contents/Frameworks/Sparkle.framework

MCP_ROOT     ?= $(HOME)/Projects/mgcrea/mgcrea-ai

# What a local build calls itself, from the two facts CI derives it from: the
# nearest `app-v*` tag and the commit count. Without this a `make install` app
# inherits the pbxproj default and sits in /Applications calling itself 1.0 —
# which, once there is an appcast, is also below the shipped build number, so
# the updater offers a developer their own build as an update.
# Empty outside a git checkout, where the pbxproj default stands: a release
# tarball is still buildable.
APP_VERSION  := $(shell git describe --tags --match 'app-v*' --abbrev=0 2>/dev/null | sed 's/^app-v//')
APP_BUILD    := $(shell git rev-list --count HEAD 2>/dev/null)
# Emitted only when XCARGS does not already carry the setting. CI passes both
# from the tag and `bundle` forwards that string to the same xcodebuild, so
# emitting them unconditionally would put each on the command line twice and
# leave the shipped version to whichever duplicate xcodebuild honours.
XCARGS       ?=
VERSION_ARGS := $(if $(findstring MARKETING_VERSION,$(XCARGS)),,$(if $(APP_VERSION),MARKETING_VERSION=$(APP_VERSION)))
VERSION_ARGS += $(if $(findstring CURRENT_PROJECT_VERSION,$(XCARGS)),,$(if $(APP_BUILD),CURRENT_PROJECT_VERSION=$(APP_BUILD)))

# A Debug build carries its own bundle identifier so its Keychain items are its
# own. This is not cosmetic: Keychain access is scoped by app identity, so a
# shared id means a debug build reads, overwrites and deletes the credentials
# the real app is holding. It must follow CONFIG.
BUNDLE_ID := io.mgcrea.bastion$(if $(filter Debug,$(CONFIG)),.debug,)
APP     ?= apps/apple/.build/Build/Products/$(CONFIG)/Bastion.app
RELEASE_APP := apps/apple/.build/Build/Products/Release/Bastion.app
# The Release build's entitlements and the Developer ID profile that validates
# them. See the comment above `sign`.
ENTITLEMENTS    := apps/apple/Bastion.entitlements
SIGNING_PROFILE := apps/apple/Bastion.provisionprofile
INSTALLED := /Applications/Bastion.app
SUPPORT := $(HOME)/Library/Application Support/$(BUNDLE_ID)

.DEFAULT_GOAL := help

help: ## Show this help
	@echo ""
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(firstword $(MAKEFILE_LIST)) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'
	@echo ""

# ─── the app ─────────────────────────────────────────────────────────────────

# The `|| true` belongs to grep, not to the pipeline: grep exits 1 on a clean
# build with nothing to report, and swallowing that must not also swallow
# xcodebuild's own failure.
app: sparkle ## Build Bastion.app and the embedded bastion-bridge
	@set -o pipefail; xcodebuild -project apps/apple/Bastion.xcodeproj -scheme Bastion \
		-configuration $(CONFIG) -derivedDataPath apps/apple/.build \
		$(VERSION_ARGS) $(XCARGS) build \
		| { grep -E 'error:|warning:|BUILD (SUCCEEDED|FAILED)' || true; }

# Quit BEFORE building, not after. `run: app` built first and killed second,
# so xcodebuild overwrote the bundle under the still-running instance — and a
# process whose on-disk code no longer validates cannot be identified by
# securityd, which answers every Keychain access with errSecCSNoSuchCode
# (-67065) and suppresses the prompt rather than showing it. The symptom is a
# credential that reads as unset for no visible reason.
run: ## Build, then (re)launch the menu bar app
	@$(MAKE) --no-print-directory stop
	@$(MAKE) --no-print-directory app
	@sleep 1 && open "$(APP)"
	@echo "Bastion running — look for the tray icon in the menu bar."

stop: ## Quit the app
	@pkill -f 'Bastion.app/Contents/MacOS/Bastion' 2>/dev/null || true

dev-config: ## Point the Debug app at the mgcrea-ai checkout instead of bundled servers
	@mkdir -p "$(SUPPORT)" && chmod 700 "$(SUPPORT)"
	@node=$$(command -v node) || { echo "no node on PATH"; exit 1; }; \
	printf '{\n  "node": "%s",\n  "repo": "%s"\n}\n' "$$node" "$(MCP_ROOT)" > "$(SUPPORT)/dev.json"
	@chmod 600 "$(SUPPORT)/dev.json"
	@echo "  $(SUPPORT)/dev.json -> $(MCP_ROOT)"

dev-clone: ## Copy the installed Release app's servers, profiles, secrets, workspaces and settings into the Debug build
	@node scripts/dev-clone.mjs $(if $(DRY),--dry-run,) $(if $(NO_INSTALLS),--no-installs,)

clean: ## Remove the app build output
	@rm -rf apps/apple/.build

# ─── the release path ────────────────────────────────────────────────────────

# Idempotent, and stamped by version.
#
# It used to re-extract on every `make app`, in place, into a directory it first
# tried to `rm -rf`. Two things were wrong with that. `unzip` cannot write the
# symlinks a framework is made of when real files are already sitting at those
# paths — it reports "deferred symlink … invalid placeholder file" and leaves
# zero-length placeholders behind — so one interrupted run poisoned every run
# after it. And the `rm -rf` that was supposed to prevent that is the step that
# failed first, which meant the guard and the thing it guarded broke together.
#
# So: extract into a fresh temporary directory that is thrown away either way,
# and stamp the result. Nothing is ever cleaned in place, a failed run leaves no
# state for the next one to inherit, and `make app` stops paying for an
# extraction it does not need. Bumping SPARKLE_VERSION invalidates the stamp.
sparkle: $(SPARKLE_STAMP) ## Download and stage the pinned Sparkle.framework

$(SPARKLE_STAMP):
	@mkdir -p apps/apple/.build/sparkle-cache $(SPARKLE_VENDOR)
	@zip="apps/apple/.build/sparkle-cache/Sparkle-$(SPARKLE_VERSION).zip"; \
	[ -f "$$zip" ] || curl -fsSL -o "$$zip" \
		"https://github.com/sparkle-project/Sparkle/releases/download/$(SPARKLE_VERSION)/Sparkle-for-Swift-Package-Manager.zip"; \
	echo "$(SPARKLE_SHA256)  $$zip" | shasum -a 256 -c - >/dev/null \
		|| { echo "  Sparkle checksum mismatch — refusing to build against it"; rm -f "$$zip"; exit 1; }; \
	tmp=$$(mktemp -d "$${TMPDIR:-/tmp}/sparkle.XXXXXX") || exit 1; \
	trap 'rm -rf "$$tmp"' EXIT INT TERM; \
	ditto -x -k "$$zip" "$$tmp" || exit 1; \
	rm -rf $(SPARKLE_FRAMEWORK) $(SPARKLE_TOOLS); \
	mkdir -p $(SPARKLE_TOOLS); \
	ditto "$$tmp/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" $(SPARKLE_FRAMEWORK) || exit 1; \
	ditto "$$tmp/bin" $(SPARKLE_TOOLS) || exit 1
	@# Sandbox-only, and this app is not sandboxed. Stripped here rather than at
	@# bundle time so a Debug build has the same Mach-O inventory as a Release
	@# one — every extra binary inside the bundle is one more thing signed, one
	@# more thing notarized, and one more thing to explain. This invalidates the
	@# vendored signature by design, which is why `sign` re-signs the framework
	@# and then asserts the team on it.
	@rm -rf $(SPARKLE_FRAMEWORK)/Versions/B/XPCServices
	@rm -f $(SPARKLE_VENDOR)/.sparkle-*
	@touch $(SPARKLE_STAMP)
	@echo "  Sparkle $(SPARKLE_VERSION) staged: $(SPARKLE_FRAMEWORK)"

# node, and the npm that came with it.
#
# npm is not a convenience here — it is how a server gets installed at all, and
# it has to be the one this exact runtime shipped with: npm's own `engines`
# range is written against its node, and pairing an arbitrary npm with a pinned
# node is the mismatch nobody would think to look for when an install fails on
# one machine and not another.
#
# Pure JavaScript, ~17MB, no Mach-O anywhere in it — checked, because a binary
# in here would be one more thing to sign, notarize and explain. It is taken
# from the arm64 tarball because npm is architecture-independent; the `lipo`
# above is for the runtime, which is not.
#
# Every tarball is checked against nodejs.org's SHASUMS256.txt for the version
# before anything is extracted, the same way `sparkle` checks its zip. A cached
# tarball that fails is deleted so the next run fetches it again rather than
# failing forever on the same bytes. The sums file is fetched over https from
# the same host as the tarball, so on its own it defends against a truncated or
# substituted download and a stale cache, not a compromised nodejs.org.
#
# NODE_PINS is the half that does: the digest of each tarball, committed here
# the way SPARKLE_SHA256 is, so a nodejs.org serving a different tarball AND a
# matching sums file still fails. One entry per `<version>-<arch>`; bumping
# NODE_VERSION means adding its line, and a version or arch with no line fails
# rather than going unpinned.
NODE_SUMS := apps/apple/.build/node-cache/SHASUMS256-v$(NODE_VERSION).txt
NODE_PINS ?= \
	24.24.0-arm64:a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14

node: ## Download, verify and stage the embedded node runtime and npm
	@mkdir -p $(STAGED) apps/apple/.build/node-cache
	@# `[ -f ]`, so an interrupted curl leaves a TRUNCATED sums file that
	@# satisfies this test forever. The verification below then finds no line for
	@# the tarball, `shasum -c` reads empty input and exits 1 — correctly failing
	@# closed — so the handler deletes both files rather than only the tarball,
	@# which used to leave the poisoned cache in place and re-download a
	@# perfectly good archive on every subsequent run.
	@[ -f "$(NODE_SUMS)" ] || curl -fsSL -o "$(NODE_SUMS)" \
		"https://nodejs.org/dist/v$(NODE_VERSION)/SHASUMS256.txt"
	@for arch in $(NODE_ARCHS); do \
		name="node-v$(NODE_VERSION)-darwin-$$arch.tar.gz"; \
		tar="apps/apple/.build/node-cache/$$name"; \
		[ -f "$$tar" ] || curl -fsSL -o "$$tar" "https://nodejs.org/dist/v$(NODE_VERSION)/$$name"; \
		grep " $$name$$" "$(NODE_SUMS)" | sed "s|  .*|  $$tar|" | shasum -a 256 -c - >/dev/null \
			|| { echo "  !! $$name does not match SHASUMS256.txt for v$(NODE_VERSION); deleted both, run 'make node' again"; \
			     rm -f "$$tar" "$(NODE_SUMS)"; exit 1; }; \
		pin=$$(printf '%s\n' $(NODE_PINS) | sed -n "s/^$(NODE_VERSION)-$$arch://p"); \
		[ -n "$$pin" ] \
			|| { echo "  !! no pinned digest for node v$(NODE_VERSION) $$arch; add it to NODE_PINS"; exit 1; }; \
		[ "$$(shasum -a 256 "$$tar" | cut -d' ' -f1)" = "$$pin" ] \
			|| { echo "  !! $$name does not match its pinned digest; deleted it, run 'make node' again"; \
			     rm -f "$$tar"; exit 1; }; \
		echo "  $$name verified"; \
		tar -xzf "$$tar" -C apps/apple/.build/node-cache \
			"node-v$(NODE_VERSION)-darwin-$$arch/bin/node"; \
	done
	@slices=""; for arch in $(NODE_ARCHS); do \
		slices="$$slices apps/apple/.build/node-cache/node-v$(NODE_VERSION)-darwin-$$arch/bin/node"; done; \
		lipo -create $$slices -output $(STAGED)/node
	@lipo -info $(STAGED)/node | sed 's/^/  /'
	@arch=$$(echo $(NODE_ARCHS) | tr ' ' '\n' | grep -m1 arm64 || echo $(NODE_ARCHS) | cut -d' ' -f1); \
		src="apps/apple/.build/node-cache/node-v$(NODE_VERSION)-darwin-$$arch"; \
		tar -xzf "apps/apple/.build/node-cache/node-v$(NODE_VERSION)-darwin-$$arch.tar.gz" \
			-C apps/apple/.build/node-cache "node-v$(NODE_VERSION)-darwin-$$arch/lib/node_modules/npm"; \
		rm -rf "$(STAGED)/npm"; \
		ditto "$$src/lib/node_modules/npm" "$(STAGED)/npm"
	@echo "  npm $$($(STAGED)/node $(STAGED)/npm/bin/npm-cli.js --version) staged"
	@# A `bin/` beside them, and the only reason it exists: a server that shells
	@# out to `npm` or `npx` BY NAME. Children are spawned with PATH=/usr/bin:/bin
	@# plus this directory, so a package's own prepare script — which is what
	@# `npm pack` runs, and therefore what a publish runs — resolves them.
	@#
	@# The flat layout above cannot do that on its own. `Resources/npm` is a
	@# DIRECTORY, so bare `npm` does not resolve there at all, and putting
	@# `Resources/npm/bin` on PATH instead fails differently: npm's own shims
	@# locate npm relative to node's prefix (`<prefix>/bin/node` plus
	@# `<prefix>/lib/node_modules/npm`), which this layout is not, and they die
	@# with "Could not determine Node.js install directory".
	@#
	@# Symlinks to the `-cli.js` entrypoints skip that detection entirely: the
	@# shebang is `#!/usr/bin/env node`, and `node` is in this same directory.
	@# Relative, so they still point at the right files once ditto'd into the
	@# bundle, and so nothing here depends on where the build ran.
	@rm -rf $(STAGED)/bin
	@mkdir -p $(STAGED)/bin
	@ln -s ../node $(STAGED)/bin/node
	@ln -s ../npm/bin/npm-cli.js $(STAGED)/bin/npm
	@ln -s ../npm/bin/npx-cli.js $(STAGED)/bin/npx
	@# Asserted here as well as in verify-servers.sh, because this is the step
	@# that could produce it wrong and the failure is otherwise invisible until
	@# a publish dies inside somebody's prepare script.
	@env -i PATH="$(abspath $(STAGED)/bin):/usr/bin:/bin" npm --version >/dev/null 2>&1 \
		|| { echo "  !! bare npm does not resolve from $(STAGED)/bin"; exit 1; }
	@echo "  bin/ staged: node, npm and npx resolve by name"

bundle: node sparkle ## Build, stage, verify and sign a Release Bastion.app
	@$(MAKE) --no-print-directory app CONFIG=Release \
		XCARGS="$(XCARGS) CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO"
	@rm -rf "$(RELEASE_APP)/Contents/Resources/node" "$(RELEASE_APP)/Contents/Resources/npm" \
		"$(RELEASE_APP)/Contents/Resources/bin"
	@ditto "$(STAGED)/node" "$(RELEASE_APP)/Contents/Resources/node"
	@ditto "$(STAGED)/npm" "$(RELEASE_APP)/Contents/Resources/npm"
	@# ditto copies the symlinks as symlinks; they are relative and resolve
	@# inside Resources/, so nothing here points outside the bundle.
	@ditto "$(STAGED)/bin" "$(RELEASE_APP)/Contents/Resources/bin"
	@# Before signing, not after. A signature over a bundle that cannot install
	@# or start a server is worth nothing, and this is the first point at which
	@# the runtime and the package manager it installs with sit side by side.
	@# Except in CI, where the signing keychain is already unlocked by now: the
	@# probe installs and runs a published npm package, so there it runs in the
	@# "Verify the artifact" step instead, after the keychain has been deleted
	@# and before anything is uploaded.
	@if [ -z "$$CI" ]; then scripts/verify-servers.sh "$(RELEASE_APP)"; \
	else echo "  install probe deferred to after signing (CI)"; fi
	@$(MAKE) --no-print-directory sign

# Inside out: node, then the bridge, then the app. A signature over a bundle is
# a signature over its contents, so anything signed after the wrapper
# invalidates it.
#
# Exactly four entitlements on the app, from apps/apple/Bastion.entitlements, and
# that is the claim. Spawning children and binding loopback need none; the app
# carried none until iCloud sync, and traded that on purpose for its identity,
# its team, its keychain group and its iCloud key-value store (docs/keychain.md).
# A set that is exact by construction is checkable, so the verification below
# asserts the signed bundle carries exactly those four, and `make audit` asserts
# the file does.
#
# All four are restricted: without the embedded Developer ID profile to validate
# them, the system kills the app at launch, on a user's Mac, long after
# notarization passed. So a Developer ID signature refuses to go ahead without
# the profile, and the Apple Development fallback, which cannot use it, signs
# with no entitlements at all.
#
# The whole identity block is ONE shell invocation because `$$id` has to survive
# across the codesign calls. Comments inside it must be shell comments on their
# own logical line, never `@#` — `@` applies to the first line of a recipe, so a
# continued `@#` is handed to sh, which has no such command.
sign: ## Sign the Release bundle (Developer ID if present, else Apple Development)
	@# `set -e`: the codesign calls below are one shell line joined by `;`, so
	@# without it a failed signature on Sparkle, node or the bridge was hidden
	@# whenever the app's own signature, the last command, succeeded.
	@set -e; \
	id=$$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $$2; exit}'); \
	ent=""; \
	if [ -n "$$id" ]; then \
		test -f "$(SIGNING_PROFILE)" || { echo "  $(SIGNING_PROFILE) is missing — a build with these entitlements and no profile is killed at launch"; exit 1; }; \
		scripts/profile-check.sh "$(SIGNING_PROFILE)" "$$id" "$(ENTITLEMENTS)"; \
		cp "$(SIGNING_PROFILE)" "$(RELEASE_APP)/Contents/embedded.provisionprofile"; \
		ent="--entitlements $(ENTITLEMENTS)"; \
	else \
		id=$$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $$2; exit}'); \
		echo "  !! no Developer ID Application certificate — signing with Apple Development."; \
		echo "     This build will NOT notarize and will not run on another Mac,"; \
		echo "     and carries no entitlements, so it cannot reach iCloud."; \
		rm -f "$(RELEASE_APP)/Contents/embedded.provisionprofile"; \
	fi; \
	test -n "$$id" || { echo "  no codesigning identity at all"; exit 1; }; \
	if [ -d "$(RELEASE_SPARKLE)" ]; then \
		codesign --force --options runtime --timestamp --sign "$$id" \
			"$(RELEASE_SPARKLE)/Versions/B/Updater.app"; \
		codesign --force --options runtime --timestamp --sign "$$id" \
			"$(RELEASE_SPARKLE)/Versions/B/Autoupdate"; \
		codesign --force --options runtime --timestamp --sign "$$id" \
			"$(RELEASE_SPARKLE)"; \
	fi; \
	if [ -x "$(RELEASE_APP)/Contents/Resources/node" ]; then \
		codesign --force --options runtime --timestamp --sign "$$id" \
			--entitlements apps/apple/node.entitlements \
			"$(RELEASE_APP)/Contents/Resources/node"; \
	fi; \
	codesign --force --options runtime --timestamp --sign "$$id" \
		"$(RELEASE_APP)/Contents/Helpers/bastion-bridge"; \
	codesign --force --options runtime --timestamp --sign "$$id" $$ent "$(RELEASE_APP)"
	@# Captured rather than piped: through `| sed` the line's status was sed's,
	@# and a bundle that failed verification passed this target.
	@out=$$(codesign --verify --deep --strict --verbose=1 "$(RELEASE_APP)" 2>&1); status=$$?; \
	printf '%s\n' "$$out" | sed 's/^/  /'; exit $$status
	@if [ -f "$(RELEASE_APP)/Contents/embedded.provisionprofile" ]; then \
		want="com.apple.application-identifier com.apple.developer.team-identifier com.apple.developer.ubiquity-kvstore-identifier keychain-access-groups"; \
	else want=""; fi; \
	got=$$(codesign -d --entitlements - --xml "$(RELEASE_APP)" 2>/dev/null | plutil -convert json -o - - 2>/dev/null \
		| python3 -c 'import json,sys; print(" ".join(sorted(json.load(sys.stdin))))' 2>/dev/null || true); \
	[ "$$got" = "$$want" ] \
		|| { echo "  the app carries '$$got', not exactly '$$want'"; exit 1; }; \
	if [ -n "$$want" ]; then echo "  entitlements are exactly the four sync needs, with the profile embedded"; \
	else echo "  no entitlements on the app (no Developer ID profile in this build)"; fi
	@# The hardened runtime is on and nothing disables library validation, so a
	@# Sparkle signed by another team fails at dlopen — at launch, on a user's
	@# Mac, long after this. Assert the team here, where the message is readable.
	@test -d "$(RELEASE_SPARKLE)" && { codesign -dv --verbose=2 "$(RELEASE_SPARKLE)" 2>&1 \
		| grep -q 'TeamIdentifier=$(TEAM_ID)' \
		|| { echo "  Sparkle is not signed by $(TEAM_ID) — library validation will reject it"; exit 1; }; \
		echo "  Sparkle signed by $(TEAM_ID)"; } || true
	@# A build whose public key is not a key cannot verify an appcast, so Sparkle
	@# refuses every update it is offered. Safe, but silently un-updatable, and
	@# the only moment anyone would notice is the release that needed to ship.
	@# So this fails rather than warns. It used to print a line for an EMPTY key
	@# only, and a truncated or mispasted one went through without a word.
	@# 44 characters of base64 ending in one `=` is a raw 32-byte ed25519 key,
	@# the only shape Sparkle reads; whether it is the RIGHT key is what
	@# `appcast` checks, by verifying a signature against it.
	@key=$$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$(RELEASE_APP)/Contents/Info.plist" 2>/dev/null); \
	[ $${#key} -eq 44 ] && printf '%s\n' "$$key" | grep -Eq '^[A-Za-z0-9+/]{43}=$$' \
		|| { echo "  !! SUPublicEDKey '$$key' is not a base64 ed25519 public key, so this build could never be updated. Run 'make sparkle-keys'." >&2; exit 1; }; \
	echo "  SUPublicEDKey is a well-formed ed25519 public key"
	@echo "  size: $$(du -sh "$(RELEASE_APP)" | cut -f1)"

# Run once, ever. The private key goes into the login keychain and the public key
# into apps/apple/Bastion-Info.plist, where it is committed.
#
# That private key is the most dangerous secret this project has: together with
# the Developer ID certificate it is enough to hand every user a new version of
# an app that holds their Shopify secret, their Keycloak password and a
# brokerage refresh token, with one click and no further question. It belongs in
# the keychain and in one repository secret, never in an org-wide one and never
# anywhere a pull_request workflow can read it.
sparkle-keys: sparkle ## Generate or reuse the EdDSA update-signing key
	@echo "Sparkle stores ONE signing key per user account, not one per app:"
	@echo "a single item under https://sparkle-project.org in the login keychain."
	@echo "If cupertino has already made one, this reuses it and Bastion ships the"
	@echo "same public key — which means one leaked key can push an update to both."
	@echo "Getting a separate key means exporting, removing the existing item, and"
	@echo "importing per release. That is a deliberate choice, so it is not made here."
	@echo ""
	@security find-generic-password -s "https://sparkle-project.org" >/dev/null 2>&1 \
		&& echo "  a key already exists — the tool will reuse it" \
		|| echo "  no key yet — the tool will create one"
	@echo ""
	@$(SPARKLE_TOOLS)/generate_keys
	@echo ""
	@echo "Put the printed public key in the SUPublicEDKey value of"
	@echo "apps/apple/Bastion-Info.plist, and commit it. The private half stays"
	@echo "in the login keychain — it is never written to this repository."

# The appcast is one item, not a history. Sparkle only needs the newest, and a
# feed that accumulates every release is a feed that has to stay consistent with
# every zip still on the CDN.
# The appcast is a RELEASE ASSET, not a site asset, and the enclosure points at the
# tag's own upload. Both halves of that matter. Publishing a release then never
# needs a site deploy, which is the only reason `/appcast.xml` in
# apps/website/public/_redirects can be a permanent 302 — and SUFeedURL is baked
# into every binary ever shipped, so it has to be a URL that outlives any decision
# about where files live. It previously wrote into the site and pointed at
# bastion.mgcrea.io/releases/Bastion-<version>.zip, a path nothing serves.
# The notes are the CHANGELOG section for the version inside the bundle, rendered
# to HTML by scripts/changelog-notes.mjs, because Sparkle renders the description
# as HTML and used to be handed raw markdown, asterisks and all. Selected by
# version and not by position, since the first section is `[Unreleased]`
# whenever the head was not retitled, and with `### Internal` left out. The
# script fails on a missing or empty section, the renderer escapes `]]>`, and
# xmllint refuses a feed that is not well-formed rather than letting every
# user's updater discover it.
# The update signature comes from the keychain on a developer's Mac and from
# $SPARKLE_ED_PRIVATE_KEY in CI, which has no keychain to have generated one in.
# Both produce the same signature over the same bytes, so the feed stays
# reproducible either way — and the failure that used to be silent is now a
# hard stop: sign_update printing nothing left `sparkle:edSignature=""` in a
# well-formed feed that xmllint happily accepted and every updater refused.
# Two more stops behind it. The extracted value must be exactly one base64
# ed25519 signature, and it must verify over the zip against the SUPublicEDKey
# in the built bundle (scripts/verify-update-signature.mjs): a signature from any other
# key is just as well-formed and just as refused.
# `stat` is called BSD-first, GNU-second: Homebrew's coreutils puts a GNU `stat`
# ahead of /usr/bin on many machines, where `-f%z` fails with "invalid option"
# and the enclosure came out as length="" — a malformed appcast whose only
# symptom is somebody else's update failing.
# `sparkle` as a prerequisite because the recipe calls $(SPARKLE_TOOLS)/sign_update,
# which only the $(SPARKLE_STAMP) rule ever puts there. It worked in CI by
# accident of ordering — `build-release` runs `bundle`, which depends on
# `sparkle` — so after a `make clean` this died with a bare "no such file or
# directory" from the shell instead of the guard below.
appcast: sparkle ## Sign the release zip and write a one-item appcast
	@test -f apps/apple/.build/Bastion.zip || { echo "run 'make build-release' first"; exit 1; }
	@version=$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
		"$(RELEASE_APP)/Contents/Info.plist"); \
	build=$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' \
		"$(RELEASE_APP)/Contents/Info.plist"); \
	length=$$(stat -f%z apps/apple/.build/Bastion.zip 2>/dev/null || stat -c%s apps/apple/.build/Bastion.zip); \
	if [ -n "$$SPARKLE_ED_PRIVATE_KEY" ]; then \
		: "# CI, which has no keychain to have generated the key in. It reaches"; \
		: "# sign_update through a file and never through argv: a private key on"; \
		: "# a command line is readable by every other process via ps."; \
		umask 077; printf '%s' "$$SPARKLE_ED_PRIVATE_KEY" > apps/apple/.build/sparkle.key; \
		raw=$$($(SPARKLE_TOOLS)/sign_update --ed-key-file apps/apple/.build/sparkle.key \
			apps/apple/.build/Bastion.zip); \
		rm -f apps/apple/.build/sparkle.key; \
	else \
		: "# A developer's Mac, where generate_keys put the key in the keychain."; \
		: "# Same signature either way, so a feed can still be produced and read"; \
		: "# locally without exporting the private key to do it."; \
		raw=$$($(SPARKLE_TOOLS)/sign_update apps/apple/.build/Bastion.zip); \
	fi; \
	signature=$$(printf '%s\n' "$$raw" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p'); \
	: "# Exactly one signature, in the shape of one. The extraction is a line"; \
	: "# match, so two matching lines give two values joined by a newline, and"; \
	: "# the old non-empty test passed anything at all. 88 characters with no"; \
	: "# newline in them is one 64-byte ed25519 signature in base64."; \
	[ $${#signature} -eq 88 ] && printf '%s\n' "$$signature" | grep -Eq '^[A-Za-z0-9+/]{86}==$$' \
		|| { echo "  !! sign_update did not produce exactly one ed25519 edSignature; not shipping a feed" >&2; exit 1; }; \
	: "# Signed by the key this bundle will check it with. sign_update uses"; \
	: "# whichever private key it is handed, and nothing else ties that key to"; \
	: "# SUPublicEDKey."; \
	key=$$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$(RELEASE_APP)/Contents/Info.plist"); \
	node scripts/verify-update-signature.mjs apps/apple/.build/Bastion.zip "$$signature" "$$key" \
		|| { echo "  !! the update signature does not verify against SUPublicEDKey; not shipping a feed" >&2; exit 1; }; \
	notes=$$(node scripts/changelog-notes.mjs "$$version" CHANGELOG.md) \
		|| { echo "  !! no release notes for $$version in CHANGELOG.md; not shipping a feed" >&2; exit 1; }; \
	printf '%s\n' \
		'<?xml version="1.0" encoding="utf-8"?>' \
		'<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">' \
		'  <channel>' \
		'    <title>Bastion</title>' \
		"    <item>" \
		"      <title>$$version</title>" \
		"      <sparkle:version>$$build</sparkle:version>" \
		"      <sparkle:shortVersionString>$$version</sparkle:shortVersionString>" \
		"      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>" \
		"      <description><![CDATA[$$notes]]></description>" \
		"      <enclosure url=\"https://github.com/mgcrea/bastion/releases/download/app-v$$version/Bastion.zip\"" \
		"                 length=\"$$length\"" \
		"                 type=\"application/octet-stream\"" \
		"                 sparkle:edSignature=\"$$signature\" />" \
		"    </item>" \
		'  </channel>' \
		'</rss>' > apps/apple/.build/appcast.xml
	@xmllint --noout apps/apple/.build/appcast.xml \
		|| { echo "  !! appcast.xml is not well-formed; not shipping it" >&2; rm -f apps/apple/.build/appcast.xml; exit 1; }
	@echo "  wrote apps/apple/.build/appcast.xml"

notarize: ## Submit the signed bundle to Apple and staple the ticket
	@# All three, not just the first. With AC_KEY_ID set and AC_KEY_PATH empty
	@# this guard passed, `ditto` spent a minute building a 60 MB zip, and
	@# notarytool then failed on an empty `--key` — after the upload rather than
	@# before it.
	@for v in AC_KEY_ID AC_ISSUER_ID AC_KEY_PATH; do \
		eval "value=\$$$$v"; \
		[ -n "$$value" ] || { echo "set AC_KEY_ID, AC_ISSUER_ID and AC_KEY_PATH first ($$v is empty)" >&2; exit 1; }; \
	done
	@ditto -c -k --keepParent "$(RELEASE_APP)" apps/apple/.build/Bastion.zip
	@xcrun notarytool submit apps/apple/.build/Bastion.zip --wait \
		--key "$$AC_KEY_PATH" --key-id "$$AC_KEY_ID" --issuer "$$AC_ISSUER_ID"
	@xcrun stapler staple "$(RELEASE_APP)"
	@# Re-zipped AFTER stapling: the ticket is written into the bundle, so the
	@# archive made before it does not carry one and Gatekeeper on a machine
	@# that is offline would reject it.
	@ditto -c -k --keepParent "$(RELEASE_APP)" apps/apple/.build/Bastion.zip
	@echo "  stapled: apps/apple/.build/Bastion.zip"

# Sequential sub-makes rather than `build-release: bundle notarize`, because
# prerequisites may run in parallel under -j and notarizing a bundle that is
# still being signed staples a ticket to a cdhash that is about to change.
build-release: ## Build, sign and notarize a shippable Bastion.app
	@$(MAKE) --no-print-directory bundle
	@$(MAKE) --no-print-directory notarize

# ─── installing ──────────────────────────────────────────────────────────────

install: app dev-config ## Install the Debug build to /Applications (development)
	@$(MAKE) --no-print-directory install-from SRC="$(APP)"

install-release: ## Install the notarized Release build (run build-release first)
	@$(MAKE) --no-print-directory install-from SRC="$(RELEASE_APP)"

install-from:
	@test -d "$(SRC)" || { echo "no app at $(SRC) — run 'make bundle' first"; exit 1; }
	@if [ -d "$(INSTALLED)" ]; then \
		id=$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$(INSTALLED)/Contents/Info.plist" 2>/dev/null); \
		case "$$id" in \
			io.mgcrea.bastion|io.mgcrea.bastion.debug) ;; \
			*) echo "refusing to replace $(INSTALLED): its identifier is '$$id'"; exit 1 ;; \
		esac; \
	fi
	@pkill -f 'Bastion.app/Contents/MacOS/Bastion' 2>/dev/null || true
	@sleep 1
	@rm -rf "$(INSTALLED)"
	@ditto "$(SRC)" "$(INSTALLED)"
	@open "$(INSTALLED)"
	@echo "installed  $(INSTALLED)"
	@echo "bridge     $(INSTALLED)/Contents/Helpers/bastion-bridge"
	@spctl -a -t exec "$(INSTALLED)" >/dev/null 2>&1 \
		&& echo "gatekeeper accepted (notarized)" \
		|| echo "NOT notarized — fine locally, but this copy will not run on another Mac"
	@echo ""
	@echo "Keychain items are scoped by bundle identifier, so a Debug install and a"
	@echo "Release install hold SEPARATE credentials. Profiles created against one"
	@echo "are invisible to the other."

uninstall: ## Remove the installed copy
	@pkill -f 'Bastion.app/Contents/MacOS/Bastion' 2>/dev/null || true
	@rm -rf "$(INSTALLED)"
	@echo "removed $(INSTALLED)"
	@echo "Credentials stay in the Keychain and profiles in Application Support."
	@echo "Remove them by hand if you mean to start clean."

smoke: app ## Prove one supervised server end to end (PROFILE=prod SERVER=shopify)
	@scripts/smoke.sh

dialect: app ## Assert Bastion serves both protocol eras (needs a profile)
	@scripts/dialect-check.sh

# The iCloud gate: one synchronizable keychain item and one key-value pair,
# named after this Mac, then every other Mac's it can see. Run it on two Macs on
# one iCloud account; each should list the other's. Needs a signed Release build
# with the Developer ID profile (`make bundle` or `make build-release`).
#
# Not after `make stop`: that pkills every Bastion.app by path, the one in
# /Applications included. The probe runs before the lock, the stores and the
# gateway, so it runs beside the copy somebody is working in.
icloud-probe: ## Prove the keychain and iCloud key-value store on the signed Release build (run on two Macs)
	@"$(RELEASE_APP)/Contents/MacOS/Bastion" -iCloudProbe YES

# The keychain migration, run for real on the signed Release build against a
# throwaway `<bundle id>.selftest` namespace, then cleaned up. The real pass
# cannot be tried before a release: it would move this Mac's credentials out
# from under the installed copy. Beside the installed copy, like icloud-probe,
# and never after `make stop`.
keychain-selftest: ## Run the keychain migration's self-test on the signed Release build
	@"$(RELEASE_APP)/Contents/MacOS/Bastion" -keychainSelfTest YES

builtin: app ## Assert Bastion's own server: the write gate, and that no tool returns a secret
	@scripts/builtin-check.sh

sync-check: app ## Assert configuration sync end to end against a file-backed cloud
	@scripts/sync-check.sh

facade: app ## Assert the tool facade end to end: the saving, the way in, the audit, the gate
	@scripts/facade-check.sh

# The other half of the money loop. A refund or a chargeback marks the row in D1;
# nothing reaches the app until this bakes the list into the next build, because
# the app is not allowed to ask anyone anything at runtime.
revocations: ## Rewrite the baked-in revocation list from D1
	@node scripts/generate-revocations.mjs

# JavaScript mints the keys and Swift accepts them, so the disagreement that
# would cost money lives between the two — and neither side's own tests can see
# it. This one compiles the real License.swift and feeds it real keys.
license-check: ## Prove a minted licence key verifies in the app's own verifier
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/license-check \
		apps/apple/Bastion/License.swift apps/apple/Bastion/Revocations.swift \
		scripts/license-check.swift
	@node --env-file-if-exists=.env scripts/license-check.mjs \
		| apps/apple/.build/license-check

audit-check: ## Prove an export signature survives a round trip, with no app and no Keychain
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/audit-check \
		apps/apple/Bastion/AuditSigning.swift \
		scripts/audit-check.swift
	@apps/apple/.build/audit-check

# swift-mcp-kit's MCPKitWiring, at the version Package.resolved pins, for the checks that
# compile app files with swiftc: the file I/O and the Codex TOML splice are the kit's, and
# Bastion's merge rules sit on top of them. Built with testing enabled, so a check can read
# the splice's internals (`@testable import`). Resolved into .build rather than DerivedData,
# so the path is known and CI, which has no checkout of the kit, fetches the pinned one.
KIT_RESOLVED = apps/apple/Bastion.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
KIT_PACKAGES = apps/apple/.build/SourcePackages
# One folder per compiler: a module built by one Swift cannot be imported by another, so an
# Xcode update builds a fresh one rather than failing until somebody cleans.
KIT_SWIFT := $(shell xcrun swiftc --version 2>&1 | head -1 | tr -dc 'a-zA-Z0-9.')
KIT_MODULE = apps/apple/.build/kit-module/$(KIT_SWIFT)
KIT_LIBRARY = $(KIT_MODULE)/libMCPKitWiring.a

# The library is the target because it is written last: an interrupted build leaves no target
# behind to look current, and a failed one removes what it wrote.
$(KIT_LIBRARY): $(KIT_RESOLVED)
	@rm -rf $(KIT_MODULE) && mkdir -p $(KIT_MODULE)
	@xcodebuild -resolvePackageDependencies -project apps/apple/Bastion.xcodeproj -scheme Bastion \
		-clonedSourcePackagesDirPath $(KIT_PACKAGES) > $(KIT_MODULE)/resolve.log 2>&1 \
		|| { cat $(KIT_MODULE)/resolve.log; rm -rf $(KIT_MODULE); exit 1; }
	@swiftc -O -enable-testing -swift-version 6 -parse-as-library -module-name MCPKitWiring \
		-emit-module -emit-module-path $(KIT_MODULE)/MCPKitWiring.swiftmodule \
		-emit-library -static -o $(KIT_LIBRARY) \
		$(KIT_PACKAGES)/checkouts/swift-mcp-kit/Sources/MCPKitWiring/*.swift \
		|| { rm -rf $(KIT_MODULE); exit 1; }

kit-wiring-module: $(KIT_LIBRARY) ## Build the pinned kit's MCPKitWiring for the swiftc checks

wiring-check: $(KIT_LIBRARY) ## Assert the config merge leaves other people's files alone
	@mkdir -p apps/apple/.build
	@swiftc -O -I $(KIT_MODULE) -L $(KIT_MODULE) -lMCPKitWiring -o apps/apple/.build/wiring-check \
		apps/apple/Bastion/ClientWiringMerge.swift \
		apps/apple/Bastion/ClientEligibility.swift \
		apps/apple/Bastion/ClientSettingsSplice.swift \
		apps/apple/Bastion/ClientLockdown.swift \
		apps/apple/Bastion/WorkspaceScope.swift \
		apps/apple/Bastion/MainPane.swift \
		apps/apple/Bastion/WorkspaceSidebar.swift \
		apps/apple/Bastion/ProjectFiles.swift \
		apps/apple/Bastion/GitExclude.swift \
		scripts/wiring-check.swift
	@apps/apple/.build/wiring-check

config-watch-check: ## Assert a client config written in place, replaced or created is noticed
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/config-watch-check \
		apps/apple/Bastion/ConfigFileWatcher.swift \
		scripts/config-watch-check.swift
	@apps/apple/.build/config-watch-check

# Read-only. Parses your actual client configs, merges in memory, and asserts
# every pre-existing key comes back deep-equal. Fixtures only cover the shapes
# somebody thought of; this covers the ones nobody would have invented.
wiring-check-real: wiring-check ## Prove the merge against the real client configs (read-only)
	@apps/apple/.build/wiring-check \
		"$(HOME)/.claude.json" \
		"$(HOME)/Library/Application Support/Claude/claude_desktop_config.json" \
		"$(HOME)/Library/Application Support/Code/User/mcp.json" \
		"$(HOME)/.codex/config.toml" \
		"$(HOME)/.claude-skitrust/.claude.json" \
		"$(HOME)/.claude/settings.json" \
		"$(HOME)/.claude-skitrust/settings.json"

# The skills half of the same trade `wiring-check` makes: the rules are pure
# functions of a folder tree, so a fake tree drives them, and the applier runs
# against a throwaway folder under $TMPDIR.
skills-check: ## Assert skill discovery, the link plan and the git exclude block, with no app
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/skills-check \
		apps/apple/Bastion/WorkspaceScope.swift \
		apps/apple/Bastion/SkillCatalog.swift \
		apps/apple/Bastion/SkillLinks.swift \
		apps/apple/Bastion/SkillLinker.swift \
		apps/apple/Bastion/GitExclude.swift \
		scripts/skills-check.swift
	@apps/apple/.build/skills-check

# Read-only. Plans against this Mac's real skills folders and real workspaces,
# with SKILL_SOURCE and every folder under SKILL_PROJECTS as sources, seeded the
# way adding them in the app seeds them, and asserts the plan would change
# nothing but links that are already broken and the missing .agents/skills half
# of a repository link. A missing workspaces file is skipped with a message.
SKILL_SOURCE ?= $(HOME)/Projects/agents-skills/global
SKILL_PROJECTS ?= $(HOME)/Projects/agents-skills/projects
SKILL_WORKSPACES ?= $(HOME)/Library/Application Support/io.mgcrea.bastion/workspaces.json
skills-check-real: skills-check ## Plan against the real skills folders and workspaces (read-only)
	@apps/apple/.build/skills-check --real "$(HOME)" "$(SKILL_SOURCE)" "$(SKILL_WORKSPACES)" "$(SKILL_PROJECTS)"

audit: app remote-check ## Assert the listener is loopback-only and refuses foreign Origin/Host
	@scripts/audit-listener.sh

# The outbound half of the same question. `audit-listener.sh` asserts what may
# reach Bastion; this asserts where Bastion may reach. A remote server's URL is
# the analogue of a command line, so "nothing arriving over the wire can name
# one" needs the same kind of check the spawn rule already has -- including that
# a server cannot be pointed back at Bastion's own gateway, where a client's
# bearer token would be replayed against every other profile.
#
# No running app needed: the rules are a pure function of a URL, and the SSE
# collapse is a pure function of a body. Compiling the two files with the checks
# beside them is the same trade `wiring-check` makes.
# The two files that had no checks and could have.
#
# `Dialect` is the dual-era translation and `HTTP` is a hand-written parser on a
# listening socket. Both were covered only end to end, and end to end is where
# they are hardest to cover: `make dialect` needs a running app AND an installed
# catalog server, so it does not run at all on a machine that has installed
# none, and `audit-listener.sh` only ever sends the parser well-formed requests.
# Malformed input against a parser that runs BEFORE authentication is exactly
# the case worth having, and it needs no app at all.
.PHONY: log-ring-check
log-ring-check: ## Check log wraparound, snapshots, delayed replies and byte eviction
	@mkdir -p apps/apple/.build
	@sed '/^\/\/\/ Post a log line/,$$d' apps/apple/Bastion/Log.swift > apps/apple/.build/RingStore.swift
	@swiftc -O apps/apple/.build/RingStore.swift scripts/log-ring-check.swift -o apps/apple/.build/log-ring-check
	@apps/apple/.build/log-ring-check

unit: log-ring-check ## Assert the translation, the parser, call capture, the audit chain, the tool-cost estimate, the usage rollup, the tool facade, the app launch ledger and the saved copy of a closed app, with no app and no network
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/unit-check \
		apps/apple/Bastion/Dialect.swift \
		apps/apple/Bastion/ServerCatalog.swift \
		apps/apple/Bastion/CustomAuthModes.swift \
		apps/apple/Bastion/ReservedEnv.swift \
		apps/apple/Bastion/ICloudProbe.swift \
		apps/apple/Bastion/KeychainMigration.swift \
		apps/apple/Bastion/DevImportDocument.swift \
		apps/apple/Bastion/RemoteEndpoint.swift \
		apps/apple/Bastion/InternalHosts.swift \
		apps/apple/Bastion/HTTP.swift \
		apps/apple/Bastion/EventStream.swift \
		apps/apple/Shared/ServerSentEvents.swift \
		apps/apple/Shared/LineFramer.swift \
		apps/apple/Bastion/CallCapture.swift \
		apps/apple/Bastion/ToolReply.swift \
		apps/apple/Bastion/AuditChain.swift \
		apps/apple/Bastion/Log.swift \
		apps/apple/Bastion/ToolCost.swift \
		apps/apple/Bastion/CallStatsRollup.swift \
		apps/apple/Bastion/WriteGate.swift \
		apps/apple/Bastion/ClientProfiles.swift \
		apps/apple/Bastion/ToolFacade.swift \
		apps/apple/Bastion/StoreFile.swift \
		apps/apple/Bastion/ConfigSync.swift \
		apps/apple/Bastion/SyncProjection.swift \
		apps/apple/Bastion/ServerApprovals.swift \
		apps/apple/Bastion/ChildLifecycle.swift \
		apps/apple/Bastion/AppLaunchLedger.swift \
		apps/apple/Bastion/AppCatalogCopy.swift \
		scripts/unit-check.swift
	@apps/apple/.build/unit-check

remote-check: ## Assert where a remote server may live, the SSE collapse, the write gate, and OAuth
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/remote-check \
		apps/apple/Bastion/RemoteEndpoint.swift \
		apps/apple/Bastion/RemoteToolCatalog.swift \
		apps/apple/Bastion/SendableJSON.swift \
		apps/apple/Bastion/InternalHosts.swift \
		apps/apple/Shared/ServerSentEvents.swift \
		apps/apple/Bastion/WriteGate.swift \
		apps/apple/Bastion/RemoteOAuth.swift \
		apps/apple/Bastion/RemoteOAuthCallback.swift \
		apps/apple/Bastion/Log.swift \
		scripts/remote-check.swift
	@apps/apple/.build/remote-check

# The other half, against REAL remote servers and a running build.
#
# A local fake would live on 127.0.0.1, which only the loopback exception lets
# through, and which skips https, the DNS pre-flight and the address check this
# exists to prove -- so this points at two real endpoints, neither needing a
# credential. mcp.stripe.com answers an unauthenticated `initialize`
# with 401, which exercises DNS pre-flight, https, the POST, the profile's
# headers, the status mapping and the sentence a client is left holding.
# docs.mcp.cloudflare.com answers unauthenticated, so the same path is driven
# through to a real tools/list -- the successful call the Stripe half can
# never prove.
#
# Not in `make audit`: it needs the network, and an audit that fails on a train
# is an audit people learn to skip.
remote-live-check: app ## Assert the remote transport end to end against Stripe (401) and Cloudflare Docs (tools/list)
	@scripts/remote-live-check.sh

# ─── the manifest ────────────────────────────────────────────────────────────

migrate: ## Plan the .mcp.json credential migration (add REPOINT=1 to rewrite them)
	@node scripts/migrate-mcp-json.mjs $(if $(REPOINT),--repoint,--plan)

servers: ## Regenerate every copy of the server list from servers.json
	@node scripts/generate-servers.mjs

servers-check: ## Fail if any generated copy has drifted from servers.json
	@node scripts/generate-servers.mjs --check

# The app's What's New pane, from the same CHANGELOG.md the appcast and the
# GitHub release notes are cut from. Release-day order matters: this runs AFTER
# the head section is retitled with its version and date, and the result is
# committed with it — otherwise the tag build fails changelog-check on a file
# the release commit forgot.
#
# It also renders the website's per-release social cards, one for each section
# that opens with a summary. Those are baked on a Mac for the font, the same
# reason og-image.png is, so the check only proves each card was rendered from
# the SVG its release would compose today — which needs no font, and so runs on
# Linux CI too, where `pnpm changelog:check` is the same pair of commands.
changelog: ## Regenerate the app's release notes and the site's release cards from CHANGELOG.md
	@node scripts/generate-changelog.mjs
	@pnpm -s -C apps/website cards

changelog-check: ## Fail if the app's release notes or release cards have drifted from CHANGELOG.md
	@node scripts/generate-changelog.mjs --check
	@pnpm -s -C apps/website cards --check

# The other direction. `servers-check` asserts every generated copy matches the
# manifest; this asserts the MANIFEST matches the servers it describes, which no
# amount of regenerating can tell you.
#
# The servers written here need the mgcrea-ai checkout; the third-party entries
# need only npm, and are checked against the published tarball Bastion would
# actually install. `--strict` because an entry that could be checked against
# neither is not a passing entry, and reading it as "skipped" is how a green run
# comes to mean less than it looks.
catalog-check: ## Fail if servers.json disagrees with the servers it describes
	@MCP_ROOT="$(MCP_ROOT)" node scripts/catalog-check.mjs --strict

# The `provenance` flags, against the registry that issued them. Deliberately
# NOT in CI and deliberately not part of `make servers`: the generator has to
# stay offline and deterministic, because servers-check is a drift gate, and
# somebody else publishing a new version overnight must not turn an unrelated
# pull request red. Run it before a release, and when adding a catalog entry.
provenance: ## Show which catalog packages build with provenance, and from where
	@node scripts/provenance-check.mjs

# The two directions are not symmetric, which is the whole design. A stale
# `true` fails, because Bastion must never claim provenance it cannot show to
# somebody deciding whether to run the code; a stale `false` is only advice,
# because a third party improving their release process is good news and good
# news must not fail a build. `--strict` promotes the advice, for a release.
provenance-check: ## Fail if a provenance claim in servers.json no longer holds
	@node scripts/provenance-check.mjs --check

# The other other direction: what is NOT in the catalog. Never run by CI and it
# fails nothing — the catalog is a starting point rather than a closed list, and
# that only stays true if somebody occasionally looks at what has been published
# since. Ranked by monthly downloads, because every directory that ranks MCP
# servers ranks them badly; the script says why in its header.
discover: ## List popular MCP packages on npm that are not in the catalog
	@node scripts/discover-servers.mjs

# ─── the icon ────────────────────────────────────────────────────────────────

# The icon is generated, never hand-drawn: one mark, three renderings. The plate
# lives in the flags rather than the artwork so the .icon layers stay separable.
ICON_MARK    := design/bastion-mark.svg
# '#' opens a comment in a Makefile, so the hexes are spelled through a variable.
HASH         := \#
ICON_PLATE    = $(HASH)FFD08A,$(HASH)F2895C
ICON_RADIUS  := 230
# Two states, not one file: the wall around the fort is the running-server
# glyph, and `MenuBarLabel` swaps them in place.
ICON_MENUBAR := design/bastion-menubar.svg design/bastion-menubar-active.svg

icon: ## Regenerate Bastion.icon and the web SVG from design/bastion-mark.svg
	@appshot icon build --from $(ICON_MARK) \
		--plate-gradient '$(ICON_PLATE)' --plate-angle 90 --mark-fraction 1.0 \
		--out apps/apple/Bastion/Bastion.icon
	@appshot icon build --from $(ICON_MARK) \
		--plate-gradient '$(ICON_PLATE)' --plate-angle 90 --mark-fraction 1.0 \
		--corner-radius $(ICON_RADIUS) --label 'Bastion' \
		--out design/bastion-icon.svg
	@# The hills bleed past the plate's corner radius by design, and nothing masks
	@# an SVG on a web page — so the vector needs the clip the OS applies for free.
	@# perl, not `sed -i`: the flag's in-place syntax differs between BSD and GNU sed
	@# and Homebrew's gnu-sed shadows the system one on some of these machines.
	@perl -pi \
		-e 's|</defs>|<clipPath id="c"><rect width="1024" height="1024" rx="$(ICON_RADIUS)"/></clipPath></defs>|;' \
		-e 's|<g transform=|<g clip-path="url($(HASH)c)" transform=|;' \
		design/bastion-icon.svg
	@# The README banner is composed from the icon above, never drawn beside it.
	@# Cupertino's lockup was hand-drawn alongside the mark and its hills stopped
	@# matching two revisions before anyone noticed.
	@node scripts/generate-lockup.mjs
	@appshot icon check --out apps/apple/Bastion/Bastion.icon
	@# The menu bar glyphs are authored, not composed — but each imageset needs
	@# its file *inside* it, so design/ stays the one copy anyone edits.
	@cp design/bastion-menubar.svg \
		apps/apple/Bastion/Assets.xcassets/MenuBarIcon.imageset/
	@cp design/bastion-menubar-active.svg \
		apps/apple/Bastion/Assets.xcassets/MenuBarIconActive.imageset/
	@echo "  copied $(notdir $(ICON_MENUBAR)) into their imagesets"
	@# The website renders its favicon, touch icon and OG card from the same two
	@# files. It reads design/ directly, so nothing is copied — but the PNGs it
	@# derives are committed, and only this command's output makes them stale.
	@echo "  next: pnpm --filter @mgcrea/bastion-website icons"

# ─── app screenshots ─────────────────────────────────────────────────────────

# One tool, `appshot` — never a pile of per-project scripts. Install it with
# `cd ~/Projects/appshot && make install`. The same binary already builds the
# icon above.
#
# `appshot` has no notion of a project root: every path resolves against the
# PROCESS working directory, and nothing is ever resolved relative to the
# config file. That is invisible here because this Makefile lives at the repo
# root and every path below is relative to it — but it is why SHOT_WEBSITE is
# `$(abspath …)` and why nothing in this block should be run by hand from
# inside apps/apple.
#
# A capture run takes over the pointer and the active app at the moment of each
# shot — don't use the machine while it runs, and a stray click can land in an
# image. It needs Screen Recording permission for the TERMINAL running it;
# nothing is granted to Bastion itself. `--wait` queues behind another
# project's run on this Mac instead of failing, which is the ordinary case here
# because cupertino captures on the same machine and the lock has no project
# key.

# The last three are the videos', not plates: `"store": false` and no
# `website` key in the config, so they are captured and gated but composed into
# nothing but the video. See `DemoSeed.InternalDemo`.
SHOT_SCREENS := running stats server log client chat licence internal-hosts internal-server \
                workspace

# Dark only. `appshot capture` does not read the config's "appearances" key —
# only `appshot run` does — so it needs its own flag, defaulting to `dark,light`.
SHOT_APPEARANCES := dark

# Everything the plates depend on, passed explicitly.
#
# A flag not passed does not default to off: it falls back to whatever is
# persisted in the CAPTURING MAC's UserDefaults. Each of these is stable on the
# machine that set this up, which is exactly why an omission survives review and
# only shows up when somebody else captures.
#
# -clientKeyPrefix is the one specific to this app. `ClientWiring.prefix` reads
# it straight out of UserDefaults, so a developer who once set `bastion-` gets
# `bastion-shopify` on every entry row of the client plate. Empty is the
# product's default; the quotes are what make the empty string survive the
# shell, and they must stay single because the whole value is already inside
# --extra-args="…".
#
# -AppleShowScrollBars matters more here than in most apps: ServerDetail has an
# outer ScrollView, ClientDetail has that plus a nested 240pt project scroller,
# and `Always` bakes a bar into every one of them.
#
# -lazyToolsDefault NO is pinned against the product's default, which has been
# on since 1.32: the stats plate's card says none of the fixture's servers load
# on demand yet, and `CallStats`'s fixture is written to match. Moving it means
# re-reading that card and recapturing every plate that shows a cost.
#
# The accent is deliberately NOT pinned. Assets.xcassets/AccentColor.colorset
# names Bastion's own ramp, so there is nothing ambient left to pin and a
# -AppleAccentColor here would be a flag that does nothing.
SHOT_ARGS := -ScreenshotMode YES \
             -clientKeyPrefix '' \
             -AppleLocale en_US \
             -AppleLanguages '(en)' \
             -AppleHighlightColor '0.698039 0.843137 1.000000 Blue' \
             -AppleShowScrollBars WhenScrolling \
             -lazyToolsDefault NO

# A floor, not the whole wait: appshot then polls frames and shoots once the
# window holds still. Left at appshot's own default because `--ready-file` makes
# it moot — DemoSeed seeds every store synchronously before a window exists, so
# the body running IS the content existing, and the app says so.
SHOT_SETTLE := 0.3

# Wallpaper tinting off for the run, and put back exactly as it was after it.
# macOS 26 tints a dark window's translucent background with the wallpaper
# behind it, so a golden held one Mac's desktop: a new wallpaper, a dynamic one
# at another hour, or another Mac failed the dark plates on a uniform shift of a
# few levels with no code change (the licence plate's sidebar, +4, on
# 2026-10-12). No launch argument reaches it, which is why it is a capture flag
# and not one of SHOT_ARGS.
SHOT_TINT := --no-wallpaper-tint

SHOT_DIR      := apps/apple/Screenshots
SHOT_SOURCE   := $(SHOT_DIR)/source
SHOT_GOLDEN   := $(SHOT_DIR)/golden
SHOT_APPSTORE := $(SHOT_DIR)/appstore
SHOT_CONFIG   := $(SHOT_DIR)/screenshots.config.json

# Absolute, because it leaves the tree this Makefile's other paths live in.
# `$(abspath)` is purely lexical and never stats, so a typo here yields a
# plausible wrong path rather than an error — and `compose website` CREATES its
# output directory, so the run would go green having written a full set into a
# directory nobody reads.
#
# Pipeline-owned: `compose website` DELETES every .png in this directory before
# writing, so nothing hand-made may be parked in it.
SHOT_WEBSITE := $(abspath apps/website/src/assets/shots)

# Release, always, and as a target-specific variable so `$(APP)` follows —
# it is recursively expanded and reads $(CONFIG). A Debug build carries the
# `.debug` bundle identifier, and `MainView.sidebarStatus` renders
# "Version 1.0.0 (debug)" from it on all five main-window plates.
# `DemoSeed` also forces `AppInfo.isDebugBuild` false, so a capture taken while
# TUNING is not wrong either — belt and braces, because the failure is silent.
screenshots screenshots-capture: CONFIG := Release

screenshots: app ## Capture, gate against the goldens, and compose both sets
	appshot run \
		--app "$(APP)" \
		--config "$(SHOT_CONFIG)" \
		--source "$(SHOT_SOURCE)" \
		--golden "$(SHOT_GOLDEN)" \
		--appstore-out "$(SHOT_APPSTORE)" \
		--website-out "$(SHOT_WEBSITE)" \
		--screens $(SHOT_SCREENS) \
		--extra-args="$(SHOT_ARGS)" \
		--settle $(SHOT_SETTLE) \
		--ready-file \
		$(SHOT_TINT) \
		--wait

screenshots-capture: app ## Capture only (no gate, no compose)
	@# --config checks $(SHOT_SCREENS) against the config's screens[].id BEFORE
	@# launching anything, so a typo staging the wrong screen under the right
	@# filename fails now rather than two minutes later.
	@# --extra-args needs the `=`: the value starts with `-`, and without it
	@# ArgumentParser reads it as appshot's own flags.
	@# --partial when SHOT_SCREENS comes from the command line, so
	@# `make screenshots-capture SHOT_SCREENS=server` recaptures one plate and
	@# leaves the other six in place. Without it, --config refuses any subset as
	@# screens that "will be missing". The default list is the full set and is
	@# still checked as one; a typo is refused either way.
	appshot capture \
		--app "$(APP)" \
		--out "$(SHOT_SOURCE)" \
		--config "$(SHOT_CONFIG)" \
		--screens $(SHOT_SCREENS) \
		$(if $(filter command line,$(origin SHOT_SCREENS)),--partial) \
		--appearances $(SHOT_APPEARANCES) \
		--extra-args="$(SHOT_ARGS)" \
		--settle $(SHOT_SETTLE) \
		--ready-file \
		$(SHOT_TINT) \
		--wait

screenshots-check: ## Fail if the captures drifted from the goldens
	@# --config checks the exact expected SET, and it is the only thing that can
	@# see two captures that are the same image — the tell that a
	@# -ScreenshotStage value did nothing and one screen was photographed twice
	@# under two names. Count and file validity say nothing about that, and each
	@# would match its golden, because the golden came from the same broken run.
	@# --require-manifest refuses a baseline nothing can vouch for: `accept`
	@# seals the goldens (sha256 per file, plus who accepted them and with what
	@# arguments) and this verifies the seal before comparing anything.
	appshot check --source "$(SHOT_SOURCE)" --golden "$(SHOT_GOLDEN)" \
		--config "$(SHOT_CONFIG)" --require-manifest

screenshots-update: ## Accept the captures as the new goldens (review the diffs first)
	appshot accept --source "$(SHOT_SOURCE)" --golden "$(SHOT_GOLDEN)"
	@$(MAKE) --no-print-directory screenshots-compose

screenshots-seal: ## Adopt the goldens on disk as the sealed baseline (one-time)
	appshot seal --golden "$(SHOT_GOLDEN)"

screenshots-selftest: ## Prove the golden gate actually fails when it should
	appshot selftest --golden "$(SHOT_GOLDEN)"

screenshots-appstore: ## Compose the framed, captioned visuals
	appshot compose appstore \
		--config "$(SHOT_CONFIG)" --source "$(SHOT_SOURCE)" --out "$(SHOT_APPSTORE)"

screenshots-website: ## Emit bare app captures into apps/website/src/assets/shots
	appshot compose website \
		--config "$(SHOT_CONFIG)" --source "$(SHOT_SOURCE)" --out "$(SHOT_WEBSITE)"

screenshots-compose: screenshots-appstore screenshots-website ## Recompose both sets (no re-capture)

# The promo video, from the captures already in $(SHOT_SOURCE): no app, no
# recording, seconds per run. Captions, timing and focus rects live in the
# config's videos[]; review videos/report/*.contact.png after every change and
# after every `make screenshots`, because the rects are capture pixels.
video: ## Render the promo video from the current captures
	appshot compose video --config "$(SHOT_CONFIG)" --from-stills "$(SHOT_SOURCE)" \
		--out "$(SHOT_DIR)/videos" --appearances $(SHOT_APPEARANCES)

# The website's tour loop: the `tour` entry in videos[], rendered from the same
# captures as the plates, so it goes stale exactly when they do and is rebuilt
# by the same hand: run it after every `make screenshots`. No re-capture and no
# app launch. appshot writes ~10 Mbps with a silent stereo track because App
# Store previews want both; a muted loop wants neither, so ffmpeg takes it down
# to a size a page can carry and drops the audio. +faststart puts the index
# first so it starts playing before the download ends. The poster is the frame
# at the entry's `poster` (3.5 s). Into public/, not src/assets: astro:assets does
# nothing for video, and `make screenshots` clears src/assets/shots.
SITE_VIDEO := $(abspath apps/website/public/video)

site-video: ## Render the website's tour loop into apps/website/public/video
	appshot compose video --config "$(SHOT_CONFIG)" --from-stills "$(SHOT_SOURCE)" \
		--out "$(SHOT_DIR)/videos" --videos tour --appearances $(SHOT_APPEARANCES)
	@mkdir -p "$(SITE_VIDEO)"
	ffmpeg -loglevel error -y -i "$(SHOT_DIR)/videos/promo/tour~dark~1920x1080.mp4" -an \
		-c:v libx264 -preset slow -crf 26 -pix_fmt yuv420p -movflags +faststart \
		"$(SITE_VIDEO)/tour.mp4"
	ffmpeg -loglevel error -y -ss 3.5 -i "$(SHOT_DIR)/videos/promo/tour~dark~1920x1080.mp4" \
		-frames:v 1 -q:v 3 "$(SITE_VIDEO)/tour.jpg"
	@ls -l "$(SITE_VIDEO)"

screenshots-doctor: ## Check what fails silently: font, Screen Recording, config
	appshot doctor --config "$(SHOT_CONFIG)"

screenshots-clean: ## Remove generated captures and composites (keeps the goldens)
	@# Deliberately not $(SHOT_WEBSITE): a clean target must not delete another
	@# half of the repo's assets, and only a full capture run regenerates them.
	@rm -rf $(SHOT_SOURCE) $(SHOT_APPSTORE) $(SHOT_DIR)/diff
	@echo "Removed generated screenshots. Goldens in $(SHOT_GOLDEN) kept."

# ─── the workspace ───────────────────────────────────────────────────────────

lint: ## oxlint the JavaScript half
	@pnpm lint

format: format-swift ## oxfmt the repo and swift-format the Swift half
	@pnpm format

format-check: format-swift-check ## Fail on unformatted files
	@pnpm format:check

# The Swift half, which had no formatter at all until this landed while the
# JavaScript half had been under oxfmt from the start.
#
# `xcrun swift-format`, not Homebrew's SwiftFormat: it ships inside the
# toolchain, so every machine that can build the app already has it and there is
# no second tool to install, pin or forget. Config is the committed
# `.swift-format`, which swift-format discovers by walking up from each file —
# no `--configuration` flag needed, and Xcode reads the same file.
#
# The paths are spelled out rather than pointing `-r` at `apps/apple`, and that
# is not tidiness: `.build/` lives under there, and swift-format has no ignore
# file — only `// swift-format-ignore-file` comments in source — so a recursive
# walk from the parent would reformat build artifacts. BastionBridge is one
# file and easy to leave out of this list; leaving it out means it silently
# stops being formatted.
SWIFT_SRC := apps/apple/Bastion apps/apple/BastionBridge apps/apple/Shared scripts

# swift-format's behaviour follows whichever Xcode is selected, so a toolchain
# bump can reformat the whole tree with no change to `.swift-format` and turn the
# gate red on code nobody edited. Assert it, so that day arrives as a sentence
# rather than a mystery diff.
#
# Asserted against `swift --version`, NOT `swift-format --version`. Xcode 27
# ships the formatter reporting its version as the literal string `main`, which
# no pin can ever match — measured on Xcode 27.0 (27A266a), Swift 6.4, a RELEASE
# build and not a beta, which is what this guard used to blame. The compiler
# reports properly, and it is the toolchain the formatter shipped inside that
# decides how it formats.
#
# One version since 2026-12-19: CI and a current Mac are both on Swift 6.4 (Xcode 27; the
# GitHub jobs run on the xcode-27 image, which macos-latest, on Xcode 26 and Swift 6.3, is
# not). Still a list: add a version only after linting this tree clean under it with
# `--strict`.
SWIFT_FORMAT_VERSIONS := 6.4
# The assertion is fatal in CI and before anything is rewritten. A local lint
# under an unlisted toolchain only warns: it changes no file, and CI still lints
# under a listed one. $(1) is `fail` or `warn`.
# A macro each recipe calls rather than a shared prerequisite, which make would
# run once per invocation with whichever mode reached it first.
swift_format_guard = v="$$(xcrun swift --version 2>/dev/null \
	| sed -n 's/.*Apple Swift version \([0-9][0-9.]*\).*/\1/p' | head -1)"; \
	ok=""; for w in $(SWIFT_FORMAT_VERSIONS); do \
	  case "$$v" in $$w|$$w.*) ok=1;; esac; \
	done; \
	if [ -z "$$ok" ]; then \
	  echo "Swift toolchain $${v:-unknown}, expected one of: $(SWIFT_FORMAT_VERSIONS) — the toolchain moved."; \
	  if [ -n "$$CI" ] || [ "$(1)" != warn ]; then \
	    echo "Reformat deliberately and add it to SWIFT_FORMAT_VERSIONS, or select a matching Xcode."; \
	    exit 1; \
	  fi; \
	  echo "Linting anyway. CI lints under $(SWIFT_FORMAT_VERSIONS) and may disagree."; \
	fi

swift-format-version:
	@$(call swift_format_guard,fail)

format-swift: ## swift-format the Swift half
	@$(call swift_format_guard,fail)
	@xcrun swift-format format --in-place --recursive --parallel $(SWIFT_SRC)

# `--strict` is what makes this a gate: without it lint prints its findings and
# still exits 0, so CI would pass while reporting every violation it found.
format-swift-check: ## Fail on unformatted Swift
	@$(call swift_format_guard,warn)
	@xcrun swift-format lint --recursive --parallel --strict $(SWIFT_SRC)

# `git blame` walks straight into the reformat commit unless it is told not to,
# and the file that says so is per-clone config, not something the repo can set
# for you. GitHub honours .git-blame-ignore-revs on its own; your terminal does
# not until this runs.
blame-setup: ## Teach git blame to skip the formatting-only commits
	@git config blame.ignoreRevsFile .git-blame-ignore-revs
	@echo "git blame will skip the commits in .git-blame-ignore-revs"

# The JavaScript half's tests: the Worker's vitest suite and the script tests
# under scripts/lib, which include the one asserting the Node minter and the
# Worker produce byte-identical licence keys against the public key compiled
# into the app. CI runs both; this is the same command.
test: ## Run the Worker and script test suites
	@pnpm test

typecheck: ## tsc the Worker and astro check the website
	@pnpm typecheck

.PHONY: help app run stop dev-config clean \
	kit-wiring-module \
	sparkle sparkle-keys appcast node bundle sign notarize build-release \
	install install-release install-from uninstall \
	smoke dialect builtin facade wiring-check wiring-check-real config-watch-check skills-check skills-check-real remote-check remote-live-check unit license-check revocations audit audit-check migrate servers servers-check changelog changelog-check catalog-check provenance provenance-check discover icon \
	screenshots screenshots-capture screenshots-check screenshots-update \
	screenshots-seal screenshots-selftest screenshots-appstore \
	screenshots-website screenshots-compose screenshots-doctor screenshots-clean video site-video \
	lint format format-check format-swift format-swift-check swift-format-version blame-setup test typecheck \
	dev-clone

# ─── deploy ──────────────────────────────────────────────────────────────────
# The same two words in every repo: `make deploy`. WHAT it deploys differs — a
# site here, a Worker there, both in bastion and cupertino — and that is the
# point. The command does not change when the repo does, so an urgent push
# never starts with remembering which half this one has.
#
# `pnpm -C apps/website release`, never `pnpm --filter <name> release`: the
# filter name differs in all twelve repos (@balise/website, swift-d1-website,
# dev-pulse-website ...) and is not derivable from the path, so the filter form
# cannot be the shared line. CI runs these very commands — see the deploy stage
# in .gitlab-ci.yml — so what ships by hand and what ships on a push to main are
# the same thing built the same way.
#
# And never a bare `pnpm deploy`: `deploy` is a pnpm builtin that ships nothing
# and exits 0.

API_URL := https://api.bastion.mgcrea.io/health

# Wrangler's d1 subcommands do not take `account_id` from wrangler.jsonc the
# way `deploy` does, and this token can reach three accounts — so without an
# explicit one they stop to ask, which inside a recipe is just a failure. Same
# value as wrangler.jsonc, which already documents it as public.
CF_ACCOUNT_ID := 0121e8859874c6fc0d674676e17d9f18

api-deploy: ## Build and publish the API Worker to Cloudflare
	@# Code expecting a table the database has not got deploys green and then
	@# fails on the first webhook. That is how this Worker spent 2026-09-07 to
	@# 09-11 returning 500 to every checkout.session.completed: migration 0002
	@# was committed, the deploy went out, `pnpm migrate` was never run, and the
	@# /health check below — a GET touching none of it — answered 200 throughout.
	@#
	@# This refuses; it does not apply. `pnpm -C apps/api migrate` stays a
	@# separate and deliberate command, and all this does is make forgetting it
	@# loud instead of silent.
	@CLOUDFLARE_ACCOUNT_ID=$(CF_ACCOUNT_ID) pnpm -C apps/api exec wrangler d1 migrations list bastion-licenses --remote 2>&1 \
		| grep -q 'No migrations to apply' \
		|| { echo 'refusing to deploy: unapplied migrations in apps/api - run: pnpm -C apps/api migrate'; exit 1; }
	pnpm -C apps/api release
	@# A green `wrangler deploy` does not prove the Worker answers. This does.
	@curl -fsS --max-time 20 -o /dev/null $(API_URL)
	@echo "deployed $(API_URL)"

SITE_URL := https://bastion.mgcrea.io/

site-deploy: ## Build and publish the website to Cloudflare
	pnpm -C apps/website release
	@# `wrangler deploy` exiting 0 is not proof the site moved. This is.
	@curl -fsS --max-time 20 -o /dev/null $(SITE_URL)
	@echo "deployed $(SITE_URL)"

# Sequential sub-makes rather than `deploy: api-deploy site-deploy`.
# Prerequisites may run in parallel under -j, and the Worker the site talks to
# has to be live before the site that talks to it.
deploy: ## Deploy both halves: the API Worker, then the website
	@$(MAKE) --no-print-directory api-deploy
	@$(MAKE) --no-print-directory site-deploy

.PHONY: deploy site-deploy api-deploy

# ─── directory goals ─────────────────────────────────────────────────────────
# A goal naming an existing directory is a target make considers already built, so
# `make docs` printed "Nothing to be done" and exited 0 — the silent success a mistyped
# goal must never have. Every root directory gets a rule that fails instead: phony, or
# make would still call it up to date, and read from the tree, so a directory added
# later is covered without editing this file.
ROOT_DIRS := $(filter-out $(APPLE_TARGETS),$(patsubst %/,%,$(wildcard */)))
$(ROOT_DIRS):
	@echo "make: '$@' is a directory, not a target. Try 'make help'." >&2; exit 2

.PHONY: $(ROOT_DIRS)

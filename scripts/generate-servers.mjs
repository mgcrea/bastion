#!/usr/bin/env node
// Generate every copy of the server list from `servers.json`.
//
// The `generate-surfaces.mjs` pattern from cupertino, applied on day one rather
// than after the list had been hand-copied into ten files. There is nothing to
// un-learn here yet — that is the point of writing it before the Gateway.
//
// ## How it writes
//
// Not whole files. Each target carries a MARKED REGION and only the region is
// replaced, because the prose around the list is worth more than the list is:
// ServerCatalog.swift opens with what the catalog is and is not, and generating
// that away to save a few lines of repetition would be a bad trade.
//
// ## --check
//
// The point of the whole exercise. `--check` regenerates into memory and exits
// non-zero if any target differs, so CI fails on drift rather than trusting
// anyone to remember. A generator without it is a convenience; with it, the
// manifest is actually the source of truth.
//
//   node scripts/generate-servers.mjs            # write
//   node scripts/generate-servers.mjs --check    # verify, write nothing

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

import { swiftString } from "./lib/swift-string.mjs";

const ROOT = dirname(dirname(fileURLToPath(import.meta.url)));
const CHECK = process.argv.includes("--check");

const read = (rel) => readFileSync(join(ROOT, rel), "utf8");

// ─── the manifest ────────────────────────────────────────────────────────────

const manifest = JSON.parse(read("servers.json"));

/**
 * Validate before writing anything.
 *
 * A generator that happily writes a malformed id into every target at once is
 * worse than the same number of hand-edits, because the blast radius is the
 * whole repo. Two classes of rule live here:
 *
 *   SHAPE     — mirrors scripts/servers.schema.json, so the manifest is checked
 *               even when nothing has opened it in an editor. Deliberately
 *               duplicated rather than pulling in a JSON Schema validator: this
 *               script has no runtime dependencies and that is worth keeping.
 *
 *   COHERENCE — what a schema cannot say. A write gate that names an env var
 *               the server does not read is a gate that gates nothing, and it
 *               would look completely fine in every editor.
 */
/** Every revision the manifest may name, oldest first. */
const DIALECTS = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25", "2026-07-28"];

/**
 * The environment names a custom server may not declare, mirrored from
 * `apps/apple/Bastion/ReservedEnv.swift`, which says why each is there. The
 * generator cannot import Swift, so the two lists are kept in step by hand;
 * `make unit` checks the Swift side against the generated catalog.
 */
const RESERVED_EXACT = new Set(["PATH", "HOME"]);
const RESERVED_PREFIXES = ["NODE_", "NPM_CONFIG_", "DYLD_", "XDG_"];
const isReserved = (name) => {
  const upper = name.toUpperCase();
  return RESERVED_EXACT.has(upper) || RESERVED_PREFIXES.some((x) => upper.startsWith(x));
};

/**
 * Names that usually hold a path, a launch argument or a binary. A variable
 * named like one must say whether its value belongs to one Mac, because iCloud
 * sync carries every value that does not, and a path set on one Mac is code
 * chosen on another.
 */
const LOOKS_LOCAL = /(_PATH|_FILE|_DIR|_ARGS|_BIN|_CONFIG|USERCONFIG)$/;

/**
 * The keys each object may hold, read from the schema wherever it says
 * `additionalProperties: false`. Read rather than retyped, so a field added
 * to the schema is allowed here at once. Without it a misspelt optional field
 * (`writeTool`, `perMac`) was dropped in silence, and with it the protection
 * it named.
 */
const SCHEMA = JSON.parse(read("scripts/servers.schema.json"));
const keysOf = (node) => new Set(Object.keys(node.properties));
const SERVER_SCHEMA = SCHEMA.definitions.server.properties;
const ALLOWED = {
  manifest: keysOf(SCHEMA),
  server: keysOf(SCHEMA.definitions.server),
  transport: Object.fromEntries(
    SERVER_SCHEMA.transport.oneOf.map((t) => [t.properties.kind.const, keysOf(t)]),
  ),
  env: keysOf(SERVER_SCHEMA.env.items),
  boolean: keysOf(SERVER_SCHEMA.env.items.properties.boolean),
  header: keysOf(SERVER_SCHEMA.env.items.properties.header),
  authMode: keysOf(SERVER_SCHEMA.authModes.items),
  callbackEnv: keysOf(SERVER_SCHEMA.callbackEnv.items),
};
const unknownKeys = (value, allowed) =>
  value && typeof value === "object" && !Array.isArray(value)
    ? Object.keys(value).filter((key) => !allowed.has(key))
    : [];

const validate = (servers) => {
  const problems = [];
  for (const key of unknownKeys(manifest, ALLOWED.manifest)) {
    problems.push(`unknown key "${key}"`);
  }
  const seen = new Set();
  // Every child's dev-checkout directory name. Unique by derivation within each
  // vendor, but not ACROSS them: an unscoped third-party package called
  // `mcp-shopify` derives the same directory as our own shopify entry, and in a
  // DEBUG build `ServerLocator` would run whichever one is on disk as both.
  const localPaths = new Set();
  const ENV_NAME = /^[A-Z][A-Z0-9_]*$/;

  for (const [i, s] of servers.entries()) {
    const at = `servers[${i}]${s.id ? ` (${s.id})` : ""}`;
    const p = (msg) => problems.push(`${at}: ${msg}`);

    // ── shape
    const unknown = (where, value, allowed) => {
      for (const key of unknownKeys(value, allowed)) p(`${where}unknown key "${key}"`);
    };
    unknown("", s, ALLOWED.server);
    if (ALLOWED.transport[s.transport?.kind]) {
      unknown("transport: ", s.transport, ALLOWED.transport[s.transport.kind]);
    }
    for (const [j, e] of (s.env ?? []).entries()) {
      unknown(`env[${j}]: `, e, ALLOWED.env);
      unknown(`env[${j}].boolean: `, e?.boolean, ALLOWED.boolean);
      unknown(`env[${j}].header: `, e?.header, ALLOWED.header);
    }
    for (const [j, m] of (s.authModes ?? []).entries()) {
      unknown(`authModes[${j}]: `, m, ALLOWED.authMode);
    }
    for (const [j, c] of (s.callbackEnv ?? []).entries()) {
      unknown(`callbackEnv[${j}]: `, c, ALLOWED.callbackEnv);
    }
    if (!/^[a-z][a-z0-9-]*$/.test(s.id ?? "")) p("id must be kebab-case");
    if (seen.has(s.id)) p("duplicate id");
    seen.add(s.id);

    for (const key of ["displayName", "summary", "dialect"]) {
      if (typeof s[key] !== "string" || !s[key]) p(`${key} is required`);
    }

    // ── the transport, and the fields it makes meaningful
    //
    // Checked before anything reads them, because every rule below this point
    // asks a different question of a child than of a remote endpoint: a child
    // has a package to install and an environment to set, and a remote server
    // has neither. A system command sits between them: a process Bastion starts
    // and supervises, but nothing to install and nothing to configure.
    const t = s.transport ?? {};
    const isChild = t.kind === "child";
    const isRemote = t.kind === "remote";
    const isSystem = t.kind === "system";
    if (!isChild && !isRemote && !isSystem) {
      p('transport.kind must be "child", "remote" or "system"');
    }

    if (isSystem) {
      // The one shape in this file that names a command line, which is exactly
      // what the KEPT rule exists to keep out of reach. It stays out of reach
      // because of WHERE it can be written, not what it says: only this
      // manifest has a system kind - `ServerStore` refuses one from a custom
      // definition - so nothing a user types and nothing arriving over the
      // wire can name one. What is checked here is that the name cannot be
      // swapped underneath: /usr/bin is on the sealed system volume.
      if (!/^\/usr\/bin\/[a-z][a-z0-9-]*$/.test(t.executable ?? "")) {
        p("transport.executable must be a program directly under /usr/bin");
      }
      if (!Array.isArray(t.arguments) || t.arguments.some((a) => !/^[a-z][a-z0-9-]*$/.test(a))) {
        p("transport.arguments must be a list of plain words — no paths, no flags");
      }
      if (typeof t.requires !== "string" || !t.requires) p("transport.requires is required");
      // A system command is somebody else's binary with no configuration
      // surface Bastion can reach: no credential to hold, no environment
      // variable of ours it reads, nothing to redirect. Every one of these
      // fields would be a promise the entry cannot keep.
      if ((s.env ?? []).length) p("a system command takes no variables: env must be empty");
      if (s.writeGate !== null) p("a system command has no gate variable: writeGate must be null");
      if (s.writeGateSense !== undefined) p("writeGateSense has no meaning on a system command");
      for (const key of ["gateBypass", "authModes", "stateEnv", "callbackEnv"]) {
        if ((s[key] ?? []).length)
          p(`a system command has nothing to configure: ${key} must be empty`);
      }
      if (t.vendor !== undefined || t.provenance !== undefined) {
        p("transport.vendor and transport.provenance are child-only — nothing is installed");
      }
    }

    if (isChild) {
      for (const key of ["npmName", "binName", "localPath"]) {
        if (typeof t[key] !== "string" || !t[key]) p(`transport.${key} is required`);
      }
      if (!["npm", "local"].includes(t.distribution)) {
        p('transport.distribution must be "npm" or "local"');
      }
      // Stated, never inferred. See the naming rule below for why.
      if (!["mgcrea", "third-party"].includes(t.vendor)) {
        p('transport.vendor must be "mgcrea" or "third-party"');
      }
      if (localPaths.has(t.localPath)) p(`transport.localPath ${t.localPath} is already taken`);
      localPaths.add(t.localPath);

      // Required, and deliberately not defaulted — the same argument as vendor.
      // A missing flag defaulting to false would be a quiet downgrade nobody
      // notices; defaulting to true would claim provenance for a package that
      // has none, to somebody deciding whether to run it. Both are worse than
      // being made to say which.
      //
      // Only a published package can carry one. `local` resolves against a
      // checkout, so there is no tarball for npm to have attested, and a remote
      // endpoint has no package at all.
      if (t.distribution === "npm") {
        if (typeof t.provenance !== "boolean") {
          p("transport.provenance is required on a published child — true or false, never absent");
        }
      } else if (t.provenance !== undefined) {
        p(
          "transport.provenance needs a published package — a local child has no tarball to attest",
        );
      }
    }
    if (isRemote && t.vendor !== undefined) {
      p("transport.vendor is child-only — nothing is installed for a remote endpoint");
    }
    if (isRemote && t.provenance !== undefined) {
      p("transport.provenance is child-only — nothing is installed for a remote endpoint");
    }

    if (isRemote) {
      // https only, and said here as well as in Swift. The Swift check is the
      // one that protects a running gateway; this one stops a bad URL reaching
      // a generated file and nine other copies of it in the first place.
      if (typeof t.url !== "string" || !t.url.startsWith("https://")) {
        p("transport.url must be an https URL");
      }
      // A remote server has no environment, so the env-var-shaped fields are
      // not merely unused - carrying one would be a promise Bastion cannot
      // keep, and it would read in every UI as if it were in force.
      if (s.writeGate !== null) p("a remote server has no environment: writeGate must be null");
      if ((s.stateEnv ?? []).length)
        p("a remote server has no on-disk state: stateEnv must be empty");
      if ((s.callbackEnv ?? []).length)
        p("a remote server has no child to redirect: callbackEnv must be empty");
    }
    // A child may carry `writeTools` too, but only INSTEAD of a `writeGate`.
    // An env gate is the stronger mechanism - the server never registers the
    // tool, rather than Bastion declining to forward it - so it is preferred
    // wherever one exists, and a server with both would have two switches on
    // one wire.
    if (isChild && (s.writeTools ?? []).length && s.writeGate !== null) {
      p("a child with a writeGate must not also list writeTools — one wire, one switch");
    }
    if (s.writeTools !== undefined && !Array.isArray(s.writeTools))
      p("writeTools must be an array");
    if (!DIALECTS.includes(s.dialect)) p(`dialect must be one of ${DIALECTS.join(", ")}`);
    if (s.docsUrl !== null && !(s.docsUrl ?? "").startsWith("https://")) {
      p("docsUrl must be an https URL or null");
    }
    if (s.writeGate !== null && !ENV_NAME.test(s.writeGate ?? "")) {
      p("writeGate must be an env var name or null");
    }
    for (const key of ["gateBypass", "authModes", "stateEnv", "callbackEnv", "env", "notes"]) {
      if (!Array.isArray(s[key])) p(`${key} must be an array`);
    }
    // A catch for an entry whose variables were forgotten, not a rule that a
    // server must have some. Two shapes honestly have none: a command that
    // ships with the Mac, and a remote server whose only way in is a sign in
    // Bastion runs, which names no variable by definition (Product Hunt).
    const signsIn = Array.isArray(s.authModes) && s.authModes.some((m) => m.kind === "oauth");
    if (!isSystem && !signsIn && Array.isArray(s.env) && s.env.length === 0) {
      p("env must not be empty (unless the entry is a system command or signs in with oauth)");
    }

    // ── the naming rule
    //
    // All three of these are mechanically derived from the id. They are written
    // out in the manifest anyway so a reader never has to reconstruct them, and
    // checked here so the two can never disagree — which is the failure that
    // makes a "helpfully" redundant field worse than no field.
    //
    // Catalog entries WE PUBLISH only. A third-party entry names somebody
    // else's package, and `@acme/mcp-foo` shipping a `foo` binary is nobody's
    // mistake - the same reason a CUSTOM server added in the app was never
    // held to this, and `ServerStore` validates those in Swift instead.
    // Nothing to derive for a remote entry: the endpoint belongs to whoever
    // operates it, and `mcp.stripe.com` is not Bastion's to name.
    //
    // The branch reads `vendor`, a STATED field, and not the scope of
    // `npmName`. Inferring it would make the check blind to the typo most
    // worth catching: `@mgcre/mcp-reddit` fails a startsWith test, gets
    // treated as somebody else's package, and passes. A rule that reads the
    // scope to decide which rules apply cannot catch a wrong scope.
    if (isChild && t.vendor === "mgcrea") {
      if (t.npmName !== `@mgcrea/mcp-${s.id}`) p(`transport.npmName must be @mgcrea/mcp-${s.id}`);
      if (t.binName !== `${s.id}-mcp`) p(`transport.binName must be ${s.id}-mcp`);
      if (t.localPath !== `mcp-${s.id}`) p(`transport.localPath must be mcp-${s.id}`);
    }
    if (isChild && t.vendor === "third-party") {
      // An entry cannot disclaim what it is. Only `binName` is genuinely free
      // here - it is the key in somebody else's `bin` map, and the only thing
      // that can check it is `catalog-check`, against the real tarball.
      if (/^@mgcrea\b/i.test(t.npmName ?? "")) {
        p("transport.vendor is third-party, but the package is ours");
      }
      // `local` means "resolves only against a checkout named by dev.json",
      // which for a stranger's package nobody has is an install button that
      // reports "not published" forever.
      if (t.distribution !== "npm") {
        p("a third-party entry must be distribution npm — nobody else's package resolves locally");
      }
      // Derived, not stated. `localPath` is read in DEBUG builds only, by
      // `ServerLocator.developmentBinaries`, and a miss there falls through
      // rather than failing - so a stated value would be an unverifiable claim
      // that nothing in a Release build ever reads.
      //
      // The SCOPE is flattened into it rather than dropped. Taking the last
      // path segment reads better and collides: `@playwright/mcp` and
      // `@netlify/mcp` both end in `mcp`, and two entries naming one directory
      // means a DEBUG build can run Netlify's checkout as Playwright. A
      // directory name nobody reads in a Release build is not worth a
      // collision to make prettier.
      const derived = (t.npmName ?? "").replace(/^@/, "").replaceAll("/", "-");
      if (t.localPath !== derived) p(`transport.localPath must be ${derived}`);
    }

    // ── coherence
    const envNames = new Set((s.env ?? []).map((e) => e.name));
    const byName = new Map((s.env ?? []).map((e) => [e.name, e]));

    for (const [j, e] of (s.env ?? []).entries()) {
      const eat = `${at}.env[${j}]${e.name ? ` (${e.name})` : ""}`;
      if (!ENV_NAME.test(e.name ?? "")) problems.push(`${eat}: name must be SCREAMING_SNAKE_CASE`);
      if (typeof e.required !== "boolean") problems.push(`${eat}: required must be a boolean`);
      if (typeof e.secret !== "boolean") problems.push(`${eat}: secret must be a boolean`);
      if (typeof e.description !== "string" || !e.description) {
        problems.push(`${eat}: description is required`);
      }

      // A variable's SHAPE. Only booleans are typed, because they are the only
      // ones where free text is a trap: every server parses them with the same
      // four-word allowlist, so `y`, `enable` and `yeah` all read as FALSE
      // without complaint. On UNIFI_PROTECT_VERIFY_TLS that is the insecure
      // direction, which is the whole reason this field exists.
      if (e.boolean !== undefined) {
        if (typeof e.boolean !== "object" || e.boolean === null) {
          problems.push(`${eat}: boolean must be an object with a default`);
        } else if (typeof e.boolean.default !== "boolean") {
          // Not defaulted to false. The default is what the SERVER does with
          // the variable unset, and guessing it wrong is exactly the bug —
          // so it has to be read off the server's schema and written down.
          problems.push(`${eat}: boolean.default must be stated, and must be a boolean`);
        }
        // A boolean is a setting, not a credential. Marking one secret would
        // hide "on" or "off" in the Keychain, where the profile editor cannot
        // read it back to show which way the switch is set.
        if (e.secret) problems.push(`${eat}: a boolean cannot be secret`);
        // Required means "will not start without it". A boolean always has an
        // answer — the default below — so it can never be missing, and the
        // editor would show a blocking warning that nothing can clear.
        if (e.required) problems.push(`${eat}: a boolean cannot be required — it has a default`);
        // `boolean.default` is a claim about what the SERVER does with the
        // variable unset, and `catalog-check` proves it against the zod schema
        // it was read from. There is no zod schema to read for somebody else's
        // package - only a built bundle - so the claim would be unverifiable
        // for the life of the entry. Unrepresentable beats unverified.
        if (isChild && t.vendor === "third-party") {
          problems.push(
            `${eat}: a third-party entry cannot declare a boolean — nothing can check its default`,
          );
        }
        // The gate is not a variable a profile sets; it is set from the
        // profile's own toggle, and `editableEnv` keeps it out of the editor.
        // Typing it would offer a control for a control.
        if (e.name === s.writeGate) {
          problems.push(`${eat}: the write gate is set from the profile toggle, not typed here`);
        }
      }

      // Whether the value belongs to one Mac. `stateEnv` variables do without
      // saying so - each is a path into this Mac's profile directory - and
      // every other variable named like a path or a launch argument has to say
      // which it is, so a new one cannot slip into iCloud sync by default.
      const inState = (s.stateEnv ?? []).includes(e.name);
      if (e.perMachine !== undefined && typeof e.perMachine !== "boolean") {
        problems.push(`${eat}: perMachine must be a boolean`);
      }
      if (isRemote && e.perMachine !== undefined) {
        problems.push(`${eat}: a header is not a local path; perMachine is for child variables`);
      }
      if (
        !isRemote &&
        !inState &&
        e.perMachine === undefined &&
        (LOOKS_LOCAL.test(e.name ?? "") || isReserved(e.name ?? ""))
      ) {
        problems.push(`${eat}: looks like a path or launch argument; state perMachine either way`);
      }
      // The catalog is exempt from the reserved-name refusal custom servers
      // meet, because it is compiled into the app. It is not exempt from sync:
      // a reserved name that travelled to another Mac would choose code there.
      if (isReserved(e.name ?? "") && !inState && e.perMachine !== true) {
        problems.push(
          `${eat}: a reserved name is allowed in the catalog only as a per-Mac variable`,
        );
      }

      // A variable's SINK. On a child it is an environment variable and there
      // is nothing to say; on a remote server there is no environment, so a
      // variable with no header is a variable that goes nowhere - collected
      // from the user, stored in the Keychain, and silently never sent.
      if (isRemote && !e.header) {
        problems.push(`${eat}: a remote server's variable needs a header, or it goes nowhere`);
      }
      if (!isRemote && e.header) {
        problems.push(
          `${eat}: header is remote-only — a child's variables are environment variables`,
        );
      }
      if (e.header && e.boolean) {
        problems.push(`${eat}: a header carries a credential, not a switch`);
      }
      if (e.header) {
        if (!/^[A-Za-z][A-Za-z0-9-]*$/.test(e.header.name ?? "")) {
          problems.push(`${eat}: header.name must be a header name`);
        }
        // The template is what keeps the word "Bearer" out of the profile, so
        // a value that never interpolates is a header sent with a literal
        // template in it - which fails upstream as an auth error, the least
        // debuggable possible symptom.
        if (typeof e.header.format !== "string" || !e.header.format.includes("{value}")) {
          problems.push(`${eat}: header.format must be a template containing {value}`);
        }
      }
    }
    if (envNames.size !== (s.env ?? []).length) p("duplicate env name");

    // A gate the server never reads gates nothing. Every one of these is a
    // switch on a destructive tool, so a typo here is a switch that is wired to
    // no wire and reads, in every UI, as if it were off.
    if (s.writeGate !== null && !envNames.has(s.writeGate)) {
      p(`writeGate ${s.writeGate} is not in env`);
    }

    // WHICH WAY THE GATE POINTS, and the reason it has to be written down
    // rather than guessed. Ours are all named `*_ALLOW_WRITES` and all point
    // the same way; nobody else's do. Of the third-party servers measured so
    // far, MDB_MCP_READ_ONLY, READONLY and ALLOW_ONLY_NON_DESTRUCTIVE_TOOLS
    // are ALL inverted - and the last one contains the word ALLOW, so a name
    // heuristic would get Kubernetes exactly backwards. Requiredness is the
    // only mechanism that cannot be wrong quietly.
    if (s.writeGateSense !== undefined && !["enables", "disables"].includes(s.writeGateSense)) {
      p('writeGateSense must be "enables" or "disables"');
    }
    if (s.writeGateSense !== undefined && s.writeGate === null) {
      p("writeGateSense has no meaning without a writeGate");
    }
    if (isRemote && s.writeGateSense !== undefined) {
      p("writeGateSense is child-only — a remote server has no environment to set");
    }
    if (isChild && t.vendor === "third-party" && s.writeGate !== null) {
      if (s.writeGateSense === undefined) {
        p("a third-party writeGate must state its writeGateSense — the convention is not ours");
      }
    }
    // A bypass is forced to "0" unconditionally, which means "off" only while
    // the gate points the usual way. Under an inverted gate "0" is the ON
    // value, so the mechanism that exists to close a hole would open one. No
    // entry needs both today; refusing the pair keeps it that way.
    if (s.writeGateSense === "disables" && (s.gateBypass ?? []).length) {
      p("gateBypass cannot be forced to 0 alongside an inverted gate — 0 would mean writes on");
    }

    for (const name of s.stateEnv ?? []) {
      if (!envNames.has(name)) p(`stateEnv names ${name}, which is not in env`);
    }
    // A callback entry carries a template as well as a name, because the URL is
    // built rather than typed. `{port}` is the whole point of the field: a
    // format without it is a constant, which is the collision the field exists
    // to remove.
    for (const c of s.callbackEnv ?? []) {
      const name = c?.name;
      if (!envNames.has(name)) p(`callbackEnv names ${name}, which is not in env`);
      if (typeof c?.format !== "string" || !c.format.includes("{port}")) {
        p(`callbackEnv ${name}: format must be a template containing {port}`);
      }
    }

    // The opposite rule to the one above, and for the opposite reason. A bypass
    // that appeared in `env` would be settable by a profile — which is exactly
    // the hole it exists to close, since setting it would enable writes while
    // the profile's own gate read as off.
    for (const name of s.gateBypass ?? []) {
      if (!ENV_NAME.test(name)) p(`gateBypass ${name} is not an env var name`);
      if (envNames.has(name)) {
        p(`gateBypass ${name} must not also be in env — a bypass is neutralised, never set`);
      }
    }
    if (s.writeGate === null && (s.gateBypass ?? []).length) {
      p("gateBypass has no meaning without a writeGate");
    }

    // A remote gate names TOOLS rather than a variable, so the coherence check
    // that catches a typo is a different one: there is no env list to check a
    // name against, and the list is a denylist, so a typo here reads as a tool
    // that is simply not gated. Only shape and duplicates are checkable
    // offline; `make dialect` is where a name meets a real tools/list.
    const toolNames = new Set();
    for (const name of s.writeTools ?? []) {
      if (typeof name !== "string" || !/^[a-zA-Z][a-zA-Z0-9_.-]*$/.test(name)) {
        p(`writeTools names ${JSON.stringify(name)}, which is not a tool name`);
      }
      if (toolNames.has(name)) p(`writeTools names ${name} twice`);
      toolNames.add(name);
    }

    const modeIds = new Set();
    for (const [j, m] of (s.authModes ?? []).entries()) {
      const mat = `${at}.authModes[${j}]${m.id ? ` (${m.id})` : ""}`;
      if (!/^[a-zA-Z][a-zA-Z0-9_-]*$/.test(m.id ?? "")) problems.push(`${mat}: bad id`);
      if (modeIds.has(m.id)) problems.push(`${mat}: duplicate id`);
      modeIds.add(m.id);
      if (typeof m.displayName !== "string" || !m.displayName) {
        problems.push(`${mat}: displayName is required`);
      }
      // Neither OAuth kind names variables, because there are none to name.
      // What differs is custody, and each kind is refused on the transport that
      // cannot honour it: `oauth` needs an endpoint to discover against, which a
      // child has not got, and `childOAuth` needs a child to call tools on,
      // which a remote server is not. Getting this wrong is not a cosmetic
      // mistake - it renders a button that opens a browser and can never
      // complete.
      const kind = m.kind ?? "env";
      const TOOLS = ["loginTool", "statusTool", "logoutTool"];
      if (!["env", "oauth", "childOAuth"].includes(kind)) {
        problems.push(`${mat}: kind must be "env", "oauth" or "childOAuth"`);
      }
      if (kind !== "childOAuth") {
        for (const key of TOOLS) {
          if (m[key] !== undefined) problems.push(`${mat}: ${key} is childOAuth-only`);
        }
      }
      if (kind === "oauth") {
        if (!isRemote) problems.push(`${mat}: an OAuth mode only makes sense on a remote server`);
        if ((m.env ?? []).length) problems.push(`${mat}: an OAuth mode names no variables`);
        continue;
      }
      if (kind === "childOAuth") {
        if (isRemote) {
          problems.push(
            `${mat}: a childOAuth mode is driven through the child's own tools, so it needs a child`,
          );
        }
        if ((m.env ?? []).length) problems.push(`${mat}: a childOAuth mode names no variables`);
        // Named, not inferred from the id. Bastion calls these by name on a
        // real child, so a wrong one is a button that fails at -32601 - and a
        // convention like `<id>_auth_login` would be a guess this file is in
        // no position to make about somebody else's tool names.
        for (const key of TOOLS) {
          if (typeof m[key] !== "string" || !m[key]) {
            problems.push(`${mat}: ${key} is required on a childOAuth mode`);
          }
        }
        continue;
      }
      if (!Array.isArray(m.env) || m.env.length === 0) {
        problems.push(`${mat}: env must be a non-empty array`);
        continue;
      }
      for (const name of m.env) {
        if (!envNames.has(name)) {
          problems.push(`${mat}: names ${name}, which is not in env`);
          continue;
        }
        // An auth mode exists precisely because the credential is optional
        // until you have chosen a mode. Marking one of its vars required would
        // make every other mode unfillable, and the profile editor would show
        // a form that cannot be satisfied.
        if (byName.get(name).required) {
          problems.push(`${mat}: ${name} is in an auth mode, so it cannot be required:true`);
        }
      }
    }
  }

  if (problems.length) {
    console.error("servers.json is invalid:\n" + problems.map((p) => `  - ${p}`).join("\n"));
    process.exit(2);
  }
};

const servers = manifest.servers;
validate(servers);

// ─── marked regions ──────────────────────────────────────────────────────────

const BANNER = "generated from servers.json by `make servers` — do not edit by hand";

/**
 * Replace the content between the markers, preserving everything outside them.
 *
 * The markers stay in the file so the boundary is visible to a reader who has
 * never heard of this script, and so a merge conflict lands inside a region
 * rather than silently reordering it.
 */
const region = (source, open, close, body, label) => {
  const start = source.indexOf(open);
  const end = source.indexOf(close);
  if (start === -1 || end === -1 || end < start) {
    console.error(`${label}: could not find the generated region (${open.trim()})`);
    process.exit(3);
  }
  return source.slice(0, start + open.length) + body + source.slice(end);
};

const targets = [];
const target = (path, next) => targets.push({ path, next });

// ─── 1. ServerCatalog.swift ──────────────────────────────────────────────────

const swiftOptionalURL = (v) => (v === null ? "nil" : `URL(string: ${swiftString(v)})`);
const swiftOptionalString = (v) => (v === null ? "nil" : swiftString(v));
const swiftStringList = (xs) => (xs.length === 0 ? "[]" : `[${xs.map(swiftString).join(", ")}]`);

const swiftAuthMode = (m) =>
  [
    `        .init(`,
    `          id: ${swiftString(m.id)},`,
    `          displayName: ${swiftString(m.displayName)},`,
    `          kind: .${m.kind ?? "env"},`,
    `          env: ${swiftStringList(m.env)},`,
    `          loginTool: ${swiftOptionalString(m.loginTool ?? null)},`,
    `          statusTool: ${swiftOptionalString(m.statusTool ?? null)},`,
    `          logoutTool: ${swiftOptionalString(m.logoutTool ?? null)}),`,
  ].join("\n");

const swiftCallbackVar = (c) =>
  `.init(name: ${swiftString(c.name)}, format: ${swiftString(c.format)})`;

const swiftCallbackList = (cs) =>
  cs.length === 0 ? "[]" : `[${cs.map(swiftCallbackVar).join(", ")}]`;

const swiftEnvVar = (e) => {
  // `summary` is the last required field, and the optionals follow it in
  // declaration order. `header` and `booleanDefault` never appear together -
  // the validator refuses a variable that is both - and `isPerMachine` is
  // written only when true, so the common case stays one line.
  const trailing = [`summary: ${swiftString(e.description)}`];
  if (e.header) {
    trailing.push(
      `header: .init(name: ${swiftString(e.header.name)}, format: ${swiftString(e.header.format)})`,
    );
  }
  if (e.boolean) trailing.push(`booleanDefault: ${e.boolean.default}`);
  if (e.perMachine === true) trailing.push("isPerMachine: true");
  return [
    `        .init(`,
    `          name: ${swiftString(e.name)},`,
    `          isRequired: ${e.required},`,
    `          isSecret: ${e.secret},`,
    ...trailing.map((line, k) => `          ${line}${k === trailing.length - 1 ? ")," : ","}`),
  ].join("\n");
};

/** The transport, as the enum payload that makes the other shapes unrepresentable. */
const swiftTransport = (t) => {
  switch (t.kind) {
    case "child":
      return [
        `      transport: .child(`,
        `        .init(`,
        `          npmName: ${swiftString(t.npmName)},`,
        `          binName: ${swiftString(t.binName)},`,
        `          distribution: .${t.distribution},`,
        `          localPath: ${swiftString(t.localPath)},`,
        `          vendor: .${t.vendor === "third-party" ? "thirdParty" : "mgcrea"},`,
        `          provenance: ${t.provenance === true})),`,
      ].join("\n");
    case "system":
      return [
        `      transport: .system(`,
        `        .init(`,
        `          executable: URL(fileURLWithPath: ${swiftString(t.executable)}),`,
        `          arguments: ${swiftStringList(t.arguments)},`,
        `          requires: ${swiftString(t.requires)})),`,
      ].join("\n");
    default:
      return `      transport: .remote(endpoint: URL(string: ${swiftString(t.url)})!),`;
  }
};

/** `/usr/bin/xcrun` + `["mcpbridge"]` → `/usr/bin/xcrun mcpbridge`, for the docs. */
const commandLine = (t) => [t.executable, ...t.arguments].join(" ");

/** `2025-11-25` → `.v2025_11_25`. Derived, so a new revision needs no edit here. */
const swiftDialect = (dialect) => `.v${dialect.replaceAll("-", "_")}`;

const swiftServer = (s) => {
  const lines = [];
  for (const note of s.notes) lines.push(note ? `    // ${note}` : "    //");
  return [
    ...lines,
    `    BastionServer(`,
    `      id: ${swiftString(s.id)},`,
    `      displayName: ${swiftString(s.displayName)},`,
    `      summary: ${swiftString(s.summary)},`,
    swiftTransport(s.transport),
    `      docsURL: ${swiftOptionalURL(s.docsUrl)},`,
    `      dialect: ${swiftDialect(s.dialect)},`,
    `      writeGate: ${swiftOptionalString(s.writeGate)},`,
    // Emitted only when it is false. The property is defaulted on the Swift
    // side, so the common case stays absent from twenty-two entries rather than
    // repeating a `true` nobody reads — the same trick as `origin`.
    ...(s.writeGateSense === "disables" ? [`      writeGateEnablesWrites: false,`] : []),
    `      writeTools: ${swiftStringList(s.writeTools ?? [])},`,
    `      gateBypass: ${swiftStringList(s.gateBypass)},`,
    s.authModes.length === 0
      ? `      authModes: [],`
      : `      authModes: [\n${s.authModes.map(swiftAuthMode).join("\n")}\n      ],`,
    `      stateEnv: ${swiftStringList(s.stateEnv)},`,
    `      callbackEnv: ${swiftCallbackList(s.callbackEnv)},`,
    `      env: [\n${s.env.map(swiftEnvVar).join("\n")}\n      ]),`,
  ].join("\n");
};

target("apps/apple/Bastion/ServerCatalog.swift", (src) =>
  region(
    src,
    `  // <generated:servers> ${BANNER}\n`,
    `  // </generated:servers>`,
    `  static let all: [BastionServer] = [\n${servers.map(swiftServer).join("\n")}\n  ]\n`,
    "ServerCatalog.swift",
  ),
);

// ─── 2. docs/servers.md ──────────────────────────────────────────────────────
//
// The reference table. It is generated because a docs table is exactly the copy
// of a list that rots first: nothing breaks when it is wrong, so nothing tells
// anyone that it is.

const mdEscape = (v) => String(v).replaceAll("|", "\\|");
const mdCode = (v) => `\`${mdEscape(v)}\``;

const mdRow = (s) =>
  [
    s.docsUrl === null ? mdEscape(s.displayName) : `[${mdEscape(s.displayName)}](${s.docsUrl})`,
    mdCode(s.id),
    s.transport.kind === "child" ? mdCode(s.transport.binName) : "—",
    s.transport.kind === "remote"
      ? `${mdCode(s.transport.url)} (remote)`
      : s.transport.kind === "system"
        ? `${mdCode(commandLine(s.transport))} (system)`
        : s.transport.distribution === "npm"
          ? `${mdCode(s.transport.npmName)} (npm${s.transport.provenance ? ", provenance" : ""})`
          : `${mdCode(s.transport.localPath)} (local)`,
    s.writeGate !== null
      ? s.writeGateSense === "disables"
        ? `${mdCode(s.writeGate)} (inverted)`
        : mdCode(s.writeGate)
      : (s.writeTools ?? []).length
        ? `${s.writeTools.map(mdCode).join(", ")} (by name)`
        : "read-only",
    s.env.filter((e) => e.secret).length || "—",
  ].join(" | ");

const mdDetail = (s) => {
  const out = [`### ${s.displayName}`, "", s.summary, ""];
  if (s.notes.length) out.push(s.notes.join("\n"), "");
  const remote = s.transport.kind === "remote";
  if (s.transport.kind === "system") {
    // No variable table: a system command takes none, and an empty table reads
    // as a rendering bug. What stands in its place is what the command needs to
    // find on the Mac, which is the question a variable table answers for the
    // other two kinds.
    out.push(
      `Runs ${mdCode(commandLine(s.transport))}. Nothing to install and no variables. ` +
        `Requires ${mdEscape(s.transport.requires)}`,
      "",
    );
  } else {
    out.push(
      remote
        ? "| Variable | Required | Secret | Sent as | Meaning |"
        : "| Variable | Required | Secret | Meaning |",
      remote ? "| --- | --- | --- | --- | --- |" : "| --- | --- | --- | --- |",
    );
  }
  for (const e of s.env) {
    // Appended rather than given a column: only three servers have any, and a
    // column that is a dash on seventy-five rows earns nothing. The sentence
    // says what unset does, which is the state a reader cannot infer.
    const boolean = e.boolean ? ` Boolean — unset means ${e.boolean.default ? "on" : "off"}.` : "";
    const local =
      e.perMachine === true || s.stateEnv.includes(e.name) ? " Per Mac — never synced." : "";
    const meaning = `${mdEscape(e.description)}${boolean}${local}`;
    const cells = [
      mdCode(e.name),
      e.required ? "yes" : "—",
      e.secret ? "yes" : "—",
      ...(remote ? [mdCode(`${e.header.name}: ${e.header.format}`)] : []),
      meaning,
    ];
    out.push(`| ${cells.join(" | ")} |`);
  }
  out.push("");
  if ((s.writeTools ?? []).length) {
    out.push(
      `Hidden with writes off: ${s.writeTools.map(mdCode).join(", ")} — and any tool the ` +
        "server annotates as not read-only. This filters what Bastion forwards; it does not " +
        "bind the server, so the credential's own scopes remain the real boundary.",
      "",
    );
  }
  if (s.authModes.length) {
    // Every kind gets its own sentence, because the parenthesis is the only
    // thing telling a reader where the credential ends up - and an OAuth mode
    // has no variables to list, so the env branch renders it as a name and a
    // dangling dash.
    const modeText = (m) => {
      switch (m.kind) {
        case "oauth":
          return `**${m.displayName}** (no variables — Bastion holds the token)`;
        case "childOAuth":
          return `**${m.displayName}** (no variables — the server holds its own token)`;
        default:
          return `**${m.displayName}** (${m.env.map(mdCode).join(" + ")})`;
      }
    };
    out.push("Satisfy exactly one of: " + s.authModes.map(modeText).join(", "), "");
  }
  if (s.stateEnv.length) {
    out.push(`Per-profile state: ${s.stateEnv.map(mdCode).join(", ")}`, "");
  }
  if (s.callbackEnv.length) {
    out.push(
      "Per-profile OAuth callback: " +
        s.callbackEnv.map((c) => `${mdCode(c.name)} as ${mdCode(c.format)}`).join(", "),
      "",
    );
  }
  if (s.gateBypass.length) {
    out.push(
      `Forced off by Bastion so the write gate is the only switch: ${s.gateBypass.map(mdCode).join(", ")}`,
      "",
    );
  }
  return out.join("\n");
};

target("docs/servers.md", (src) =>
  region(
    src,
    `<!-- <generated:servers> ${BANNER} -->\n`,
    `<!-- </generated:servers> -->`,
    [
      "",
      "| Server | Id | Binary | Source | Write gate | Secrets |",
      "| --- | --- | --- | --- | --- | --- |",
      ...servers.map(mdRow).map((r) => `| ${r} |`),
      "",
      ...servers.map(mdDetail),
    ].join("\n"),
    "docs/servers.md",
  ),
);

// ─── 3. apps/website/src/data/servers.ts ─────────────────────────────────────
//
// The marketing site names the catalog and prints every id with its gate. That
// is a claim about this manifest, so the site reads a generated copy rather
// than a typed one — a page that counts differently from the app it describes
// is the drift this generator exists to make impossible, and it is the copy
// nobody would notice was wrong.
//
// Only the fields the page renders are emitted. The env matrix and the auth
// modes are the app's business and would put every secret's NAME on a public
// page for no reader's benefit.

const tsString = (v) => JSON.stringify(v);
const tsOptionalString = (v) => (v === null ? "null" : tsString(v));

const tsServer = (s) =>
  [
    "  {",
    `    id: ${tsString(s.id)},`,
    `    displayName: ${tsString(s.displayName)},`,
    `    summary: ${tsString(s.summary)},`,
    `    writeGate: ${tsOptionalString(s.writeGate)},`,
    // A flag, not the list. The page needs to know that a server gated by tool
    // name has a write path — without it, every such child read as read-only —
    // and it has no use for the names themselves.
    `    gatesByName: ${(s.writeTools ?? []).length > 0},`,
    `    transport: ${tsString(s.transport.kind)},`,
    `    vendor: ${tsString(s.transport.vendor ?? null)},`,
    `    provenance: ${s.transport.provenance === true},`,
    `    dialect: ${tsString(s.dialect)},`,
    "  },",
  ].join("\n");

target("apps/website/src/data/servers.ts", (src) =>
  region(
    src,
    `// <generated:servers> ${BANNER}\n`,
    `// </generated:servers>`,
    `export const SERVERS: Server[] = [\n${servers.map(tsServer).join("\n")}\n];\n`,
    "apps/website/src/data/servers.ts",
  ),
);

// ─── the counts written out in prose ─────────────────────────────────────────
//
// Three files state the size of the catalog in words, in the middle of
// sentences, and all three sat OUTSIDE the generated regions above — so
// `--check` could not see them. They drifted exactly as you would expect: the
// iOS Simulator entry landed in 1.12.0 and docs/servers.md still said
// "thirty-three entries — eleven servers written here", while SECURITY.md
// undercounted the child entries in the paragraph that disclaims liability for
// third-party server code.
//
// Not generated, because each number is welded into a different sentence and
// rewriting prose from a script is how prose stops reading like prose. Asserted
// instead: the sentence stays hand-written, and the number in it has to be
// right. Whitespace is collapsed first because every one of these wraps across
// a line break.
const WORDS = [
  "zero",
  "one",
  "two",
  "three",
  "four",
  "five",
  "six",
  "seven",
  "eight",
  "nine",
  "ten",
  "eleven",
  "twelve",
  "thirteen",
  "fourteen",
  "fifteen",
  "sixteen",
  "seventeen",
  "eighteen",
  "nineteen",
];
const TENS = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"];

const inWords = (n) => {
  if (n < 20) return WORDS[n];
  if (n > 99) return String(n);
  const unit = n % 10;
  return unit === 0 ? TENS[Math.floor(n / 10)] : `${TENS[Math.floor(n / 10)]}-${WORDS[unit]}`;
};

const children = servers.filter((s) => s.transport.kind === "child");
const counts = {
  total: servers.length,
  children: children.length,
  own: children.filter((s) => s.transport.vendor === "mgcrea").length,
  third: children.filter((s) => s.transport.vendor !== "mgcrea").length,
  remote: servers.filter((s) => s.transport.kind === "remote").length,
  system: servers.filter((s) => s.transport.kind === "system").length,
  // A child's write gate: an environment variable, or else tool names.
  gated: children.filter((s) => s.writeGate || (s.writeTools ?? []).length).length,
  envGated: children.filter((s) => s.writeGate).length,
  toolGated: children.filter((s) => !s.writeGate && (s.writeTools ?? []).length).length,
};

// Each claim names the file, the sentence to look for, and which count the word
// in it has to equal. The regex captures the number word only; the surrounding
// text is what pins it to the right sentence.
const CLAIMS = [
  ["docs/servers.md", /The catalog seeds ([a-z-]+) entries/, "total"],
  ["docs/servers.md", /entries — ([a-z-]+) servers written here/, "own"],
  ["docs/servers.md", /written here, ([a-z-]+) somebody else publishes/, "third"],
  ["docs/servers.md", /publishes, ([a-z-]+) endpoints/, "remote"],
  ["docs/servers.md", /operate, and ([a-z-]+) (?:command|commands) that/, "system"],
  ["docs/servers.md", /The ([a-z-]+) children written here/, "own"],
  ["docs/servers.md", /The ([a-z-]+) third-party children/, "third"],
  ["docs/servers.md", /The ([a-z-]+) remote entries/, "remote"],
  ["SECURITY.md", /of the catalog's ([a-z-]+) child entries/, "children"],
  ["apps/website/public/llms.txt", /([A-Za-z-]+) entries are in the catalog/, "total"],
  ["apps/website/public/llms.txt", /([A-Za-z-]+) are servers written here/, "own"],
  ["apps/website/public/llms.txt", /([A-Za-z-]+) more are child processes/, "third"],
  ["apps/website/public/llms.txt", /([A-Za-z-]+) are https endpoints/, "remote"],
  [
    "apps/website/public/llms.txt",
    /endpoints, and ([a-z-]+) (?:is a command|are commands) that/,
    "system",
  ],
  ["apps/website/public/llms.txt", /([A-Za-z-]+) of the [a-z-]+ children sit behind/, "gated"],
  ["apps/website/public/llms.txt", /of the ([a-z-]+) children sit behind/, "children"],
  ["apps/website/public/llms.txt", /two shapes\. ([A-Za-z-]+) have an environment/, "envGated"],
  ["apps/website/public/llms.txt", /The other ([a-z-]+) — [A-Z]/, "toolGated"],
  ["README.md", /a _catalog_ of ([a-z-]+), listed/, "total"],
  ["README.md", /\*\*Catalog\*\* +\| ([a-z-]+) seeded servers/, "total"],
  ["README.md", /None of the ([a-z-]+) catalog servers/, "total"],
  ["README.md", /The ([a-z-]+) children written here run/, "own"],
];

let miscounted = 0;
for (const [path, pattern, key] of CLAIMS) {
  const flat = read(path).replace(/\s+/g, " ");
  const found = flat.match(pattern);
  const want = inWords(counts[key]);
  if (!found) {
    console.error(`${path}: could not find the sentence matching ${pattern}`);
    miscounted += 1;
    continue;
  }
  if (found[1].toLowerCase() !== want) {
    console.error(`${path}: says "${found[1]}" where the catalog has ${counts[key]} (${want})`);
    miscounted += 1;
  }
}

if (miscounted) {
  // A warning when writing, because `make servers` cannot fix a sentence — only
  // a person can. A failure under --check, because that is the gate.
  console.error(
    `\n${miscounted} prose count(s) disagree with servers.json. Edit the sentences named above.`,
  );
  if (CHECK) process.exit(1);
}

// ─── write or check ──────────────────────────────────────────────────────────

let drifted = 0;
for (const { path, next } of targets) {
  const before = read(path);
  const after = next(before);
  if (before === after) continue;
  if (CHECK) {
    console.error(`drift: ${path}`);
    drifted += 1;
  } else {
    writeFileSync(join(ROOT, path), after);
    console.log(`updated ${path}`);
  }
}

if (CHECK) {
  if (drifted) {
    console.error(`\n${drifted} file(s) out of date — run \`make servers\` and commit the result.`);
    process.exit(1);
  }
  console.log(`servers.json: ${servers.length} servers, ${targets.length} targets up to date`);
} else if (!targets.length) {
  console.log("nothing to generate");
}

// Tests for the shape rules `generate-servers.mjs` enforces before it writes.
//
// Run as a subprocess against a copy, because the validator runs at import and
// exits: each case is the real script reading a mutated `servers.json` in a
// throwaway root, with `--check` so nothing is ever written. Only validation is
// under test, so the targets it would compare against are not copied, and a
// manifest that passes stops later on a missing file, never on "is invalid".

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, describe, it } from "node:test";
import { fileURLToPath } from "node:url";

const SCRIPTS = dirname(fileURLToPath(import.meta.url));
const REPO = dirname(SCRIPTS);
const work = mkdtempSync(join(tmpdir(), "bastion-servers-"));
after(() => rmSync(work, { recursive: true, force: true }));

mkdirSync(join(work, "scripts", "lib"), { recursive: true });
for (const rel of [
  "scripts/generate-servers.mjs",
  "scripts/servers.schema.json",
  "scripts/lib/swift-string.mjs",
]) {
  copyFileSync(join(REPO, rel), join(work, rel));
}
const manifest = readFileSync(join(REPO, "servers.json"), "utf8");

/** Validate `servers.json` as `mutate` leaves it; return what was said. */
const validate = (mutate = () => {}) => {
  const doc = JSON.parse(manifest);
  mutate(doc);
  writeFileSync(join(work, "servers.json"), JSON.stringify(doc, null, 2));
  const run = spawnSync(process.execPath, [join(work, "scripts/generate-servers.mjs"), "--check"], {
    encoding: "utf8",
  });
  return run.stderr;
};
const server = (doc, id) => doc.servers.find((s) => s.id === id);
const invalid = (stderr) => stderr.includes("servers.json is invalid");

describe("generate-servers.mjs: unknown keys", () => {
  it("passes the manifest as it is", () => {
    assert.equal(invalid(validate()), false);
  });

  it("refuses a misspelt writeTools, which would unhide every write tool", () => {
    const said = validate((doc) => {
      const s = doc.servers.find((x) => x.writeTools?.length);
      s.writeTool = s.writeTools;
      delete s.writeTools;
    });
    assert.ok(invalid(said), said);
    assert.match(said, /writeTool\b/);
  });

  it("refuses a misspelt perMachine, which would send a path to every Mac", () => {
    const said = validate((doc) => {
      // One the path-like-name rule does not cover, so nothing else notices.
      const e = doc.servers
        .flatMap((s) => s.env ?? [])
        .find(
          (x) => x.perMachine === true && !/(_PATH|_FILE|_DIR|_ARGS|_BIN|_CONFIG)$/.test(x.name),
        );
      e.perMac = true;
      delete e.perMachine;
    });
    assert.ok(invalid(said), said);
    assert.match(said, /perMac\b/);
  });

  it("refuses an unknown key in a transport, a header and the manifest itself", () => {
    assert.ok(invalid(validate((doc) => (server(doc, "npm").transport.npmname = "x"))));
    assert.ok(
      invalid(
        validate((doc) => {
          const e = doc.servers.flatMap((s) => s.env ?? []).find((x) => x.header);
          e.header.fromat = "Bearer {value}";
        }),
      ),
    );
    assert.ok(invalid(validate((doc) => (doc.server = []))));
  });
});

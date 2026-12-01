// Shared by the macOS and Linux bundle tests (bundle-start.mjs, update-unix.mjs):
// a home of its own for N8 Tray with one fake app in it, and the checks that
// read what N8 Tray writes there. No dependencies.
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));

export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export function parseOptions(argv = process.argv.slice(2)) {
  return Object.fromEntries(argv.reduce((acc, a, i, all) => (a.startsWith("--") ? [...acc, [a.slice(2), all[i + 1]]] : acc), []));
}

export async function until(what, fn, ms = 30000) {
  const end = Date.now() + ms;
  let last;
  while (Date.now() < end) {
    try {
      const v = await fn();
      if (v) return v;
    } catch (e) {
      last = e;
    }
    await sleep(250);
  }
  throw new Error(`Timed out waiting for ${what}${last ? `: ${last.message}` : ""}`);
}

function freePort() {
  return new Promise((ok) => {
    const s = createServer().listen(0, "127.0.0.1", () => {
      const { port } = s.address();
      s.close(() => ok(port));
    });
  });
}

/** A home with one fake app that starts with N8 Tray, as the WebDriver test has. */
export async function makeHome(fakeExe) {
  const fake = resolve(fakeExe);
  const home = mkdtempSync(join(tmpdir(), "n8tray-bundle-"));
  const install = join(home, "apps", "fake");
  mkdirSync(install, { recursive: true });
  mkdirSync(join(home, "modules"), { recursive: true });
  copyFileSync(fake, join(install, basename(fake)));
  copyFileSync(join(here, "../../../../spec/examples/icons/voicedock.svg"), join(install, "one.svg"));
  const port = await freePort();
  writeFileSync(
    join(home, "modules", "fakeone.json"),
    JSON.stringify({
      contract: 2,
      id: "fakeone",
      name: "Fake one",
      version: "1.0.0",
      group: "Test",
      installDir: install,
      icon: "one.svg",
      autoStartDefault: true,
      status: { type: "http", url: `http://127.0.0.1:${port}/n8/v2/status`, intervalSeconds: 1, timeoutMs: 1000 },
      run: {
        program: basename(fake),
        args: ["--status", "http", "--port", String(port), "--interval-seconds", "1", "--id", "fakeone", "--exit-after-seconds", "240"],
        stop: { type: "http", graceSeconds: 5 },
      },
    }),
  );
  return home;
}

const readJson = (file) => {
  try {
    return JSON.parse(readFileSync(file, "utf8"));
  } catch {
    return null;
  }
};

/** N8 Tray's status snapshot (status.json) in the home, or null. */
export const status = (home) => readJson(join(home, "status.json"));

/** The fake app is running under N8 Tray, as the host's own snapshot says. */
export const fakeIsHosted = (home) => status(home)?.apps?.some((a) => a.id === "fakeone" && a.running === true) ?? false;

/** The tail of every log file in the home, for a failure's report. */
export function logTails(home, lines = 60) {
  const logs = join(home, "logs");
  if (!existsSync(logs)) return "(no logs folder)";
  return readdirSync(logs)
    .map((name) => `--- ${join(logs, name)}\n${readFileSync(join(logs, name), "utf8").split("\n").slice(-lines).join("\n")}`)
    .join("\n");
}

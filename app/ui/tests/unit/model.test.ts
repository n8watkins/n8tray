import { describe, expect, it } from "vitest";
import { busy, empty, healthy, pinned, trouble, updateFailed, updating } from "../../preview/fixtures";
import { cpu, memory, percent } from "../../src/format";
import { nextIndex } from "../../src/keyboard";
import {
  allAppsGroups,
  componentActions,
  mainViewApps,
  mbText,
  memoryChoices,
  memoryDefault,
  memoryHint,
  pinWords,
  sections,
  hubApps,
  points,
  restartAction,
  rowAction,
  rowFigures,
  runStart,
  rowLine,
  statusCard,
  updateLine,
} from "../../src/model";

const app = (id: string, s = busy) => s.apps.find((a) => a.id === id)!;

describe("rows", () => {
  it("offer one action: Stop while running, Start while not", () => {
    expect(rowAction(app("voicedock"))?.kind).toBe("stop");
    expect(rowAction(app("n8commentary"))?.kind).toBe("start");
    expect(rowAction({ ...app("voicedock"), actions: [] })).toBeNull();
  });

  it("keep Restart for the panel, only while running", () => {
    expect(restartAction(app("voicedock"))?.id).toBe("restart");
    expect(restartAction(app("n8commentary"))).toBeNull();
  });

  it("show memory measured plus reported, and say when most of it is in WSL", () => {
    expect(rowFigures(app("voicedock"))).toEqual({ memory: "643 MB", sub: "12% CPU" });
    expect(rowFigures(app("leadscraper"))).toEqual({ memory: "1.2 GB", sub: "in WSL" });
    expect(rowFigures(app("n8commentary"))).toBeNull();
  });

  it("put what happens now first, then failures, alerts and the summary", () => {
    expect(rowLine(app("n8hotkeys", trouble))).toEqual({ text: "Restarting", tone: "normal" });
    expect(rowLine(app("voicedock", trouble)).tone).toBe("problem");
    expect(rowLine(app("leadscraper"))).toEqual({ text: "Over its 1 GB warning", tone: "attention" });
    expect(rowLine(app("n8hotkeys")).text).toBe("6 hotkeys registered");
  });

  it("are one list in the snapshot's order, hidden and own-icon apps left out", () => {
    const shown = hubApps({ ...busy, apps: [...busy.apps, { ...app("voicedock"), id: "x", hosted: false }] });
    expect(shown.map((a) => a.id)).not.toContain("x");
    expect(sections(hubApps(busy)).map((g) => g.name)).toEqual([null]);
  });

  it("name the component in per-component actions", () => {
    const vd = app("voicedock");
    expect(componentActions(vd, vd.components[0]).map((c) => c.label)).toEqual(["Start Kokoro", "Stop Kokoro"]);
  });
});

describe("status card", () => {
  it("lead with the reason, else with what runs", () => {
    expect(statusCard(busy).big).toBe("Lead Scraper is over its 1 GB warning");
    expect(statusCard(healthy).big).toBe("2 of 3 running");
    expect(statusCard(empty).big).toBe("No apps installed yet");
  });
});

describe("drawing and words", () => {
  it("scale points into the box from zero", () => {
    expect(points([0, 10], 10, 10)).toBe("0.0,9.0 10.0,2.9");
    expect(points([], 10, 10)).toBe("");
    expect(points([0, 0, 10], 10, 10, undefined, 2, 2)).toBe("10.0,2.9");
  });

  it("start a sparkline where the latest run starts", () => {
    expect(runStart([0, 0, 5, 6])).toBe(2);
    expect(runStart([3, 0, 5])).toBe(2);
    expect(runStart([1, 2])).toBe(0);
    expect(runStart([0, 0])).toBe(2);
  });

  it("format memory and CPU", () => {
    expect(memory(1229)).toBe("1.2 GB");
    expect(memory(42.4)).toBe("42 MB");
    expect(cpu(0)).toBe("0% CPU");
    expect(cpu(0.14)).toBe("0.1% CPU");
    expect(cpu(12.4)).toBe("12% CPU");
    expect(percent(null)).toBe("-");
  });

  it("move through lists with arrows, Home and End", () => {
    expect(nextIndex("ArrowDown", -1, 3)).toBe(0);
    expect(nextIndex("ArrowDown", 2, 3)).toBe(2);
    expect(nextIndex("ArrowUp", 0, 3)).toBe(0);
    expect(nextIndex("End", 0, 3)).toBe(2);
    expect(nextIndex("Home", 2, 3)).toBe(0);
    expect(nextIndex("a", 1, 3)).toBeNull();
  });
});

describe("updates", () => {
  it("say nothing without one", () => {
    expect(updateLine(busy.update)).toBeNull();
  });

  it("offer Install, then show the download, then Try again after a failure", () => {
    expect(updateLine(trouble.update)).toEqual({ text: "N8 Tray 0.3.0 is available", detail: null, action: "install", progress: null, problem: false });
    expect(updateLine(updating.update)).toEqual({ text: "Downloading N8 Tray 0.3.0: 42%", detail: null, action: null, progress: 0.42, problem: false });
    expect(updateLine({ ...updating.update, progress: null })?.progress).toBeNull();
    expect(updateLine({ ...trouble.update, install: "installing" })?.action).toBeNull();
    const failed = updateLine(updateFailed.update);
    expect(failed?.action).toBe("retry");
    expect(failed?.problem).toBe(true);
    expect(failed?.text).toBe("Update to 0.3.0 failed");
    expect(failed?.detail).toContain("signature");
  });
});

describe("pinned apps (D32)", () => {
  it("keep the main view to pinned apps and those in trouble, and list both groups in All apps", () => {
    expect(mainViewApps(pinned).map((a) => a.id)).toEqual(["leadscraper", "voicedock"]);
    expect(allAppsGroups(pinned).map((g) => [g.heading, g.apps.map((a) => a.id)])).toEqual([
      ["In the main view", ["leadscraper", "voicedock"]],
      ["Not in the main view", ["n8hotkeys", "n8commentary"]],
    ]);
    // Every app in the main view: one group.
    expect(allAppsGroups(healthy).map((g) => g.heading)).toEqual(["In the main view"]);
    expect(allAppsGroups(empty)).toEqual([]);
  });

  it("say Pin or Unpin with the app's name", () => {
    expect(pinWords(app("voicedock", pinned))).toMatchObject({ text: "Unpin", label: "Unpin VoiceDock" });
    expect(pinWords(app("n8commentary", pinned))).toMatchObject({ text: "Pin", label: "Pin N8 Commentary" });
  });

  it("head the status card with the pinned counts, and say when nothing is pinned", () => {
    expect(statusCard(pinned).big).toBe("Lead Scraper: Over its 1 GB warning");
    expect(statusCard(pinned).small).toBe("1 of 1 running · N8 768 MB in all");
    const none = { ...pinned, reason: null, ...{ pinnedRunning: 0, pinnedTotal: 0, pinnedText: "Nothing pinned" } };
    expect(statusCard(none).big).toBe("Nothing pinned");
    // All pinned apps run, with others behind the more line: the count, not "Everything".
    const calm = { ...pinned, reason: null };
    expect(statusCard(calm).big).toBe("1 of 1 running");
  });
});

describe("memory warning (D38)", () => {
  it("is off until set, and says so", () => {
    const vd = app("voicedock", pinned);
    expect(vd.memoryWarningMb).toBeNull();
    expect(memoryHint(vd)).toBe("Off: no warning, however much memory it uses");
    expect(memoryHint(app("leadscraper", pinned))).toBe("Needs attention when memory stays above this");
  });

  it("turns on at the app's suggestion, else 1 GB", () => {
    expect(memoryDefault(app("voicedock", pinned))).toBe(2048);
    expect(memoryDefault({ ...app("voicedock", pinned), suggestedWarningMb: null })).toBe(1024);
  });

  it("offers the presets, the suggestion and the value in force, smallest first", () => {
    const vd = app("voicedock", pinned);
    const choices = memoryChoices(vd);
    expect(choices.map((c) => c.text)).toEqual(["250 MB", "500 MB", "1 GB", "2 GB", "4 GB"]);
    expect(choices.filter((c) => c.suggested).map((c) => c.label)).toEqual(["2 GB, suggested"]);
    expect(choices.some((c) => c.checked)).toBe(false);
    // A 900 MB suggestion and a hand-set 3000 MB join the presets.
    const odd = { ...vd, suggestedWarningMb: 900, memoryWarningMb: 3000 };
    expect(memoryChoices(odd).map((c) => c.text)).toEqual(["250 MB", "500 MB", "900 MB", "1 GB", "2 GB", "2.9 GB", "4 GB"]);
    expect(memoryChoices(odd).find((c) => c.mb === 3000)?.checked).toBe(true);
  });

  it("says megabytes as the host does", () => {
    expect(mbText(500)).toBe("500 MB");
    expect(mbText(1024)).toBe("1 GB");
    expect(mbText(1536)).toBe("1.5 GB");
  });
});

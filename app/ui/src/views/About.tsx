// About N8 Tray: the version, and the release page while an update names one.
import type { HostSnapshot } from "../bindings/HostSnapshot";
import { openUpdate } from "../api";
import { Glyph } from "../components/Glyph";

export function About({ snapshot }: { snapshot: HostSnapshot }) {
  return (
    <div class="flyout-inner">
      <p class="say about">N8 Tray {snapshot.version}</p>
      {snapshot.update.url && (
        <div class="opens single">
          <button class="link" onClick={() => openUpdate()}>
            <Glyph name="web" /> <span>Release page</span>
          </button>
        </div>
      )}
    </div>
  );
}

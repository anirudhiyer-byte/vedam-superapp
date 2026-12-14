/**
 * Calling · TeleCMI browser SDK (@telecmi/piopiyjs) loads.
 *
 * The SDK does `_interopRequireDefault(require("jssip")).default.WebSocketInterface` when its module loads.
 * jssip 3.14 marks itself __esModule without a default export, so that is undefined and the Caller Console's
 * browser phone failed with "Couldn't load the browser phone" (TypeError: reading 'WebSocketInterface').
 * package.json pins the SDK's jssip to 3.13.6 (pnpm override); this test fails if that ever regresses.
 */
import { createRequire } from "node:module";
import { describe, expect, it } from "vitest";

describe("@telecmi/piopiyjs", () => {
  it("gets jssip's WebSocketInterface the way the SDK imports it", () => {
    const sdkRequire = createRequire(createRequire(import.meta.url).resolve("@telecmi/piopiyjs"));
    const jssip = sdkRequire("jssip");
    const asDefault = jssip && jssip.__esModule ? jssip : { default: jssip };
    expect(typeof asDefault.default?.WebSocketInterface).toBe("function");
  });

  it("imports without throwing and exports the PIOPIY constructor", async () => {
    const mod = await import("@telecmi/piopiyjs");
    expect(typeof mod.default).toBe("function");
  });
});

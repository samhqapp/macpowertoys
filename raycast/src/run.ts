import { getApplications, open, showHUD } from "@raycast/api";
import { existsSync } from "fs";
import { join } from "path";

export function openTool(toolID: string) {
  return async function run() {
    await open(`macpowertoys://open/${toolID}`);
  };
}

export function runAction(actionID: string) {
  return async function run() {
    await open(`macpowertoys://run/${actionID}?activate=1`);
  };
}

// Portman and Event Viewer are their own apps, each with its own link scheme (docs/SEPARATE_APPS.md).
export function openSeparateApp(toolID: string, name: string) {
  return async function run() {
    const bundleId = `com.surajmandal.macpowertoys.${toolID}`;
    const apps = await getApplications();
    if (apps.some((item) => item.bundleId === bundleId)) {
      await open(`macpowertoys.${toolID}://open/${toolID}`);
    } else {
      await showHUD(`${name} is its own app now. Install it first.`);
    }
  };
}

// Pro builds embed the Pro helper app; the free build has no Pro tools, so the link would do nothing.
async function hasPro() {
  const apps = await getApplications();
  const app = apps.find(
    (item) => item.bundleId === "com.surajmandal.macpowertoys",
  );
  return (
    app !== undefined &&
    existsSync(join(app.path, "Contents/Helpers/MacPowerToys Pro.app"))
  );
}

export function openProTool(toolID: string, name: string) {
  return async function run() {
    if (await hasPro()) {
      await open(`macpowertoys://open/${toolID}`);
    } else {
      await showHUD(`${name} needs MacPowerToys Pro`);
    }
  };
}

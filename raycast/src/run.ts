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

// The separate apps (docs/SEPARATE_APPS.md) have no command here: Raycast lists them as apps, so each would appear twice.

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

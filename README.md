# DefiladeSE — Defilade Script Extender & Mod Menu (v1.0.0)

**DefiladeSE** is a lightweight, open Script Extender, Mod Loader, Mod Configuration Menu (MCM), and Live Inspector framework for **Defilade** (Godot Engine 4.7.1).

Built strictly on Godot's official GDExtension C ABI — **zero `Defilade.exe` patching, zero `Defilade.pck` modification, zero `.bat` installers**, 100% Vortex and Manual drag-and-drop compatible.

---

## Installation (Vortex or Manual)

### Option A — Vortex (Recommended)
1. Click **Mod Manager Download** (or drag `DefiladeSE_v1.0.0.zip` into Vortex) and enable the mod.
2. Vortex automatically deploys the files to your Defilade root directory and backs up the original `libsentry.windows.release.x86_64.dll` for clean one-click uninstall.
3. Launch Defilade and press **`F9`** in-game to open the Mod Menu.

### Option B — Manual Installation (Drag & Drop)
1. Open your Defilade installation folder (e.g. `C:\Program Files (x86)\Steam\steamapps\common\Defilade Demo`).
2. *(Optional)* To keep original Sentry crash telemetry active alongside DefiladeSE, rename the existing `libsentry.windows.release.x86_64.dll` to `libsentry_orig.dll` first. (Not required—DefiladeSE also runs cleanly standalone.)
3. Extract the contents of `DefiladeSE_v1.0.0.zip` directly into your Defilade root folder (overwrite `libsentry.windows.release.x86_64.dll` when prompted).
4. Launch Defilade via Steam and press **`F9`** in-game.

### Uninstallation
- **Vortex:** Disable or Remove the mod in Vortex.
- **Manual:** Delete `mods\DefiladeSE` and `libsentry.windows.release.x86_64.dll`, then either rename `libsentry_orig.dll` back or click **Steam → Properties → Installed Files → Verify integrity of game files**.

See `docs/MODDER_SDK_GUIDE.md` for the full Modder API reference.

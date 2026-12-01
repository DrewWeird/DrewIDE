# DrewIDE

A privacy-first IDE built from [VSCodium](https://github.com/VSCodium/vscodium)'s build scripts
(VS Code source with Microsoft telemetry and branding removed), plus a small DrewIDE layer:
Sakura Noir branding, a curated extension bundle for the stack below, and fixes for issues found
while testing Azure deployment.

**Stack covered:** Azure App Service · C# / EF Core · React + TypeScript · MSSQL / MySQL ·
Python + PySide/PyQt · Claude Code (no Copilot).

## Build

The same commands work on macOS (Terminal) and Windows (**Git Bash**). Build on the OS you want
the app for.

```sh
git clone --recursive https://github.com/DrewWeird/DrewIDE.git   # VSCodium is a submodule
cd DrewIDE
./build.sh                # full build: fetch VS Code source, patch, compile, package
./build.sh --skip-source  # rebuild from the already-downloaded source (faster)
./build.sh --post-only    # only redo packaging (extensions, installer/signing, dist/)
```

Already cloned without `--recursive`? Run `git submodule update --init`.

| | macOS | Windows |
|---|---|---|
| Output | `dist/DrewIDE.app` | `dist/DrewIDE-UserSetup-<arch>-<version>.exe` (per-user installer, no admin) and the unpacked app in `dist/DrewIDE-win32-<arch>/` |
| Installs to | wherever you put the app (e.g. `/Applications`) | `%LOCALAPPDATA%\Programs\DrewIDE` |
| Settings & extensions | `~/.drewide` | `%USERPROFILE%\.drewide` |

### macOS requirements

Xcode, Node 24, Python 3.11+ (`python3.13` from Homebrew is fine), `jq`, `rustup`, `git-lfs`:
`brew install python@3.13 jq rustup git-lfs`.

### Windows requirements

Run in **PowerShell**, then open a new **Git Bash** window for the build:

```powershell
winget install --id Git.Git -e                # Git Bash (includes git-lfs)
winget install --id CoreyButler.NVMforWindows -e
nvm install 24.18.0; nvm use 24.18.0          # Node version from upstream-vscodium/.nvmrc
winget install --id Python.Python.3.11 -e
winget install --id jqlang.jq -e
winget install --id Rustlang.Rustup -e
winget install --id Microsoft.VisualStudio.2022.BuildTools -e
git config --global core.longpaths true       # node_modules paths exceed 260 characters
```

Then open **Visual Studio Installer → Build Tools 2022 → Modify** and select the
**Desktop development with C++** workload plus, under *Individual components*,
**MSVC v143 – VS 2022 C++ x64/x86 Spectre-mitigated libs (Latest)** (on Windows on ARM, also the
ARM64 Spectre libs). VS Code's native modules and the Rust CLI need them.

Tips: clone to a short path such as `C:\src\DrewIDE`, and expect the first build to take longer
than on macOS (Windows Defender scans `node_modules`). The installer is unsigned, so SmartScreen
shows *Windows protected your PC* the first time: **More info → Run anyway**.

## Layout

| Path | What it is |
|---|---|
| `build.sh` | Stages VSCodium into `work/`, applies the DrewIDE layer, runs VSCodium's build, packages the app (and on Windows the installer) into `dist/` |
| `upstream-vscodium/` | VSCodium build scripts (git submodule pinned to a commit — **not edited**) |
| `Branding/product.json` | DrewIDE identity, merged over VSCodium's `product.json` |
| `Branding/DrewIDE/` | Brand kit (icons, artwork, guide). `App/` holds the original icons (opaque black square corners) |
| `Branding/DrewIDE/App-rounded/` | The approved icon set with transparent corners — the source for `Branding/generated/`. Made from `App/DrewIDE.png` by `Branding/tools/round-corners.swift` (artwork inside the rounded square unchanged; outside, black becomes transparent and the pink glow is kept) |
| `Branding/make-assets.sh` | **macOS only.** Regenerates `Branding/generated/` (`.icns`, `.ico`, Start tiles, installer BMPs, Welcome icon, watermarks). Run it after changing the brand kit and commit the result |
| `Branding/generated/` | Committed output of `make-assets.sh`, laid out like VSCodium's `src/stable/` overlay — builds on any OS just copy it |
| `Branding/workbench/` | Empty-editor watermarks (light/dark/high-contrast) from the simplified `</>` glyph |
| `patches/*.patch` | DrewIDE patches to VS Code source, applied after VSCodium's |
| `extensions/bundle.txt` | Pinned extensions installed on first launch — `bundle` (shipped in the app) or `download` |
| `extensions/fetch.sh` | Downloads + **verifies** every extension at build time for the build machine's platform (rejects packages missing their code or built for another OS); bundles the `bundle` ones and records URL + SHA-256 for the rest |
| `extensions/vsix.py` | The portable package checks `fetch.sh` uses (zip contents, platform, checksum) |
| `extensions/drewide-core/` | Built-in extension: Sakura Noir theme, recommended settings, first-run install, self-repair |
| `work/`, `dist/` | Build output (safe to delete) |

## DrewIDE changes vs. VSCodium

- **Identity:** `DrewIDE`, `drewide` CLI, bundle id `com.drewide.app`, settings in `~/.drewide`
  (separate from VSCodium/VS Code). No update server (`update.mode: none`).
- **Microsoft sign-in uses device code first** (`patches/drewide-msauth-device-code-first.patch`).
  The browser/loopback flow hangs on this Mac (in VS Code too): the browser reaches
  `http://localhost:<port>` without the auth code, and MSAL shows its "signed in" page anyway.
  Setting: `microsoft-authentication.preferDeviceCode` (default `true`); the browser flow is still
  offered as fallback.
- **Azure extensions come from Microsoft's GitHub releases.** Open VSX's builds of Azure Resources
  (0.12.7, 0.13.1–0.13.3) and Azure App Service (0.26.5 on Open VSX, 0.27.0) are missing
  `dist/extension.bundle` and fail to activate (`command 'azureTenantsView.addAccount' not found`).
- **Small app, verified downloads:** only the Azure extensions (8.5 MB) ship inside the app. The other
  14 are downloaded on first launch from the exact URL checked at build time and installed only if
  their SHA-256 matches. Source maps are stripped (~300 MB). App size ≈ VSCodium's (~620 MB).
- **Self-repair:** on every launch DrewIDE Core checks each bundled extension still has its code and
  reinstalls the known-good bundled version if an update broke it. Commands:
  *DrewIDE: Repair Bundled Extensions*, *Install Bundled Extensions*, *Apply Recommended Settings*.
- **Recommended settings** are written once to your user `settings.json` (only keys you have not set):
  telemetry off, extension auto-update off (update checks stay on), Sakura Noir, JetBrains Mono.

## Monthly update

```sh
git -C upstream-vscodium pull origin master   # new VSCodium release (tracks the VS Code version)
./build.sh                                    # patches/*.patch must still apply — the build stops if not
git commit -am "Update VSCodium to <version>" # records the new submodule commit
```

To bump an extension, edit its version in `extensions/bundle.txt`; `fetch.sh` refuses broken builds.

## Fonts

The brand guide uses **JetBrains Mono** (code, terminal) and **Inter** (interface, via VSCodium's
`workbench.experimental.fontFamily`). macOS: `brew install --cask font-jetbrains-mono font-inter`.
Windows: install both from [jetbrains.com/lp/mono](https://www.jetbrains.com/lp/mono/) and
[rsms.me/inter](https://rsms.me/inter/) (right-click the font files → *Install for all users*).
Both fall back to system fonts if missing.

## Licensing

VS Code source and VSCodium scripts are MIT. Bundled extensions keep their own licenses
(Claude Code is Anthropic's proprietary extension; the C# extension is the open
`muhammad-sammy.csharp` build using Samsung's netcoredbg debugger). Microsoft-only extensions
(C# Dev Kit, Pylance, Remote-SSH, Copilot) are not included.

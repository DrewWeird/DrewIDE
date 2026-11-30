# DrewIDE

A privacy-first IDE built from [VSCodium](https://github.com/VSCodium/vscodium)'s build scripts
(VS Code source with Microsoft telemetry and branding removed), plus a small DrewIDE layer:
Sakura Noir branding, a curated extension bundle for the stack below, and fixes for issues found
while testing Azure deployment.

**Stack covered:** Azure App Service · C# / EF Core · React + TypeScript · MSSQL / MySQL ·
Python + PySide/PyQt · Claude Code (no Copilot).

## Build

```sh
git clone --recursive https://github.com/DrewWeird/DrewIDE.git   # VSCodium is a submodule
./build.sh                # full build: fetch VS Code source, patch, compile, package
./build.sh --skip-source  # rebuild from the already-downloaded source (faster)
./build.sh --post-only    # only redo packaging (extensions, signing, dist/)
```

Output: `dist/DrewIDE.app`. Requirements: Xcode, Node 24, Python 3.11+ (`python3.13` from
Homebrew is fine), `jq`, `rustup` and `git-lfs` (`brew install rustup git-lfs`).

## Layout

| Path | What it is |
|---|---|
| `build.sh` | Stages VSCodium into `work/`, applies the DrewIDE layer, runs VSCodium's build, packages `dist/DrewIDE.app` |
| `upstream-vscodium/` | VSCodium build scripts (git submodule pinned to a commit — **not edited**) |
| `Branding/product.json` | DrewIDE identity, merged over VSCodium's `product.json` |
| `Branding/DrewIDE/` | Brand kit (icons, artwork, guide). The build generates the `.icns`, `.ico` and PNGs it needs |
| `Branding/workbench/` | Empty-editor watermarks (light/dark/high-contrast) from the simplified `</>` glyph |
| `patches/*.patch` | DrewIDE patches to VS Code source, applied after VSCodium's |
| `extensions/bundle.txt` | Pinned extensions installed on first launch — `bundle` (shipped in the app) or `download` |
| `extensions/fetch.sh` | Downloads + **verifies** every extension at build time (rejects packages missing their code); bundles the `bundle` ones and records URL + SHA-256 for the rest |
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
`workbench.experimental.fontFamily`). Install them: `brew install --cask font-jetbrains-mono font-inter`.
Both fall back to macOS system fonts if missing.

## Licensing

VS Code source and VSCodium scripts are MIT. Bundled extensions keep their own licenses
(Claude Code is Anthropic's proprietary extension; the C# extension is the open
`muhammad-sammy.csharp` build using Samsung's netcoredbg debugger). Microsoft-only extensions
(C# Dev Kit, Pylance, Remote-SSH, Copilot) are not included.

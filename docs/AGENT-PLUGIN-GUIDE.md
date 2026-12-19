# Agent guide: creating and migrating plugins for krnr Extensions

You are an AI coding agent. Your job is to **create a new plugin** or **migrate an existing
Raycast extension** so it runs in **krnr Extensions**, the companion app that powers plugins in
**krnr Dock** (a macOS dock/launcher). This document is self-contained: you do not need any other
context. Read it fully before changing code.

> **Project status (Dec 2026):** the runtime, the headless test host, the krnr Extensions app and
> the native rendering in krnr Dock (List, Detail, actions/⌘K) work. `Form` and `Grid` are not
> rendered yet. "Done" means: builds with `build-extension.mjs`, passes `test-host.mjs` (section 9)
> and — if krnr Extensions is installed — runs from krnr Dock's search after `--install`.
> The test host answers `UI/render`, toasts/HUD, `Storage/*`, `Clipboard/copy`, `Application/open`,
> push/pop and logs every other API call as "not implemented by the test host" — that log line is
> **not** a failure.

---

## 1. Mental model (read this first)

- A krnr plugin **is a Raycast extension**. Same folder layout, same `package.json` manifest,
  same `@raycast/api` imports, same React components. Do **not** port to another API.
- krnr Extensions runs the plugin in a Node 22 worker and renders the React tree **natively** inside
  krnr Dock's search panel (no browser, no DOM, no CSS).
- The runtime provides these modules — never bundle them:
  `@raycast/api`, `react`, `react/jsx-runtime`.
- Everything else (including `@raycast/utils`, `node-fetch`, SDKs) **is bundled** into one
  CommonJS file per command by `runtime/tools/build-extension.mjs`.
- Goal of a migration: **minimal diff**. Keep the extension buildable for Raycast too, unless the
  user says otherwise.

## 2. Folder layout

Source (what you edit) — standard Raycast layout:

```
my-plugin/
  package.json          # Raycast manifest (name, title, commands, preferences, dependencies)
  src/<command>.tsx     # one entry file per command; file name == command "name"
  assets/               # icons referenced by the manifest (optional)
  tsconfig.json         # optional
```

Built (what krnr Extensions loads) — produced by the build tool, never edit by hand:

```
~/Library/Application Support/krnr Extensions/extensions/<package.json name>/
  package.json          # copied manifest
  <command>.js          # one CommonJS bundle per command
  assets/
```

## 3. Tools (in the krnr-extensions repo)

| Tool | Purpose |
|---|---|
| `runtime/tools/build-extension.mjs <src> [--out <dir>] [--install]` | Bundle each command; `--install` writes to the folder krnr Extensions loads |
| `runtime/tools/test-host.mjs <runtime.js> <built-dir> <command> [options]` | Run a command **headless**, print the rendered UI tree, simulate search/actions |
| `runtime/build.sh` | Builds `runtime/dist/runtime.js` (needed once for `test-host.mjs`) |

`test-host.mjs` options:

- `--search <text>` — types into the search bar (calls the extension's `onSearchTextChange`)
- `--action <title>` — loads the first item's action panel and triggers the action with that title
- `--pref name=value` — sets a preference (repeatable). Required preferences without a value are reported.
- `--arg name=value` — sets a command argument (repeatable)
- `--wait <ms>` — how long to wait for async data before printing the tree (default 800; use 3000+ for network calls)

Prerequisites: Node 22+, and inside the plugin folder `npm install` (or `npm ci`). If the plugin has
no local esbuild, the build tool uses the one from `runtime/` (after `runtime/build.sh`), or install
it in the plugin: `npm install --save-dev esbuild`.

## 4. Workflow: migrate an existing Raycast extension

1. **Inventory.** Read `package.json` (`commands`, `preferences`, `dependencies`) and every file in
   `src/`. List every symbol imported from `@raycast/api` and `@raycast/utils`.
2. **Check compatibility** against the support matrix (section 6). For each unsupported symbol,
   plan a replacement (section 7). Do not start editing before this list is complete.
3. **Install & build:**
   ```bash
   cd my-plugin && npm install
   node <krnr-extensions>/runtime/tools/build-extension.mjs . --out ./krnr-dist
   ```
   Fix build errors in the source, not in `krnr-dist/`.
4. **Test headless** for every command (view commands at least with one search):
   ```bash
   node <krnr-extensions>/runtime/tools/test-host.mjs <krnr-extensions>/runtime/dist/runtime.js \
        ./krnr-dist <command> --pref apiToken=… --search "test" --wait 3000
   ```
   Check: no `CRASH`, no `not supported` errors, the tree shows the expected `list-item`s,
   and `--action "<title>"` produces the expected effect (toast, clipboard, open URL …).
5. **Install** for the user: `build-extension.mjs . --install`. krnr Extensions picks it up.
6. **Report** to the user: what changed (file + reason), which features are degraded, which
   preferences they must fill in krnr Dock › Settings › Plugins.

## 5. Workflow: create a new plugin

1. Create the layout from section 2. Minimal `package.json`:
   ```json
   {
     "name": "jira-assets",
     "title": "Jira Assets",
     "description": "Search Jira Assets objects",
     "author": "akrnr",
     "license": "MIT",
     "icon": "icon.png",
     "commands": [
       { "name": "search-assets", "title": "Search Assets", "description": "Search objects by name", "mode": "view" }
     ],
     "preferences": [
       { "name": "baseUrl", "type": "textfield", "required": true, "title": "Base URL", "description": "https://jira.example.com" },
       { "name": "apiToken", "type": "password", "required": true, "title": "API Token", "description": "Personal access token" }
     ],
     "dependencies": { "@raycast/api": "^1.100.0", "@raycast/utils": "^1.19.0" },
     "devDependencies": { "esbuild": "^0.25.0", "typescript": "^5.6.0", "@types/react": "^19.0.0", "@types/node": "^22.0.0" }
   }
   ```
2. Write `src/<command>.tsx` with a default-exported React component (view) or async function (no-view).
3. Build, test, install as in section 4 steps 3–5.

Reference pattern for a search-as-you-type list backed by an HTTP API:

```tsx
import { Action, ActionPanel, getPreferenceValues, Icon, List, showToast, Toast } from "@raycast/api";
import { useFetch } from "@raycast/utils";
import { useState } from "react";

type Prefs = { baseUrl: string; apiToken: string };
type Obj = { id: string; label: string; objectKey: string; objectType: { name: string } };

export default function SearchAssets() {
  const { baseUrl, apiToken } = getPreferenceValues<Prefs>();
  const [query, setQuery] = useState("");
  const { data, isLoading } = useFetch<{ values: Obj[] }>(
    `${baseUrl}/rest/assets/1.0/aql/objects?qlQuery=${encodeURIComponent(`Name like "${query}"`)}`,
    {
      headers: { Authorization: `Bearer ${apiToken}`, Accept: "application/json" },
      execute: query.length >= 2,
      keepPreviousData: true,
      onError: (e) => showToast({ style: Toast.Style.Failure, title: "Search failed", message: e.message }),
    },
  );
  return (
    <List isLoading={isLoading} onSearchTextChange={setQuery} throttle searchBarPlaceholder="Search assets …">
      {(data?.values ?? []).map((o) => (
        <List.Item
          key={o.id}
          title={o.label}
          subtitle={o.objectKey}
          accessories={[{ tag: o.objectType.name }]}
          actions={
            <ActionPanel>
              <Action.OpenInBrowser url={`${baseUrl}/secure/insight/assets/${o.objectKey}`} />
              <Action.CopyToClipboard title="Copy Key" content={o.objectKey} />
            </ActionPanel>
          }
        />
      ))}
    </List>
  );
}
```

## 6. Support matrix (`@raycast/api`)

Status of the krnr runtime (based on Vicinae's Raycast compatibility layer). **✅ works, ⚠️ partial, ❌ unsupported.**

| Area | Status | Notes |
|---|---|---|
| `List`, `List.Section`, `List.Item`, `List.Item.Detail` (+ `Metadata`), `List.EmptyView`, `List.Dropdown` | ✅ | Main target of krnr Dock; prefer `List` |
| `Detail` (markdown + metadata) | ✅ | |
| `ActionPanel`, `ActionPanel.Section`, `Action`, `Action.CopyToClipboard`, `Action.Paste`, `Action.OpenInBrowser`, `Action.Open`, `Action.Push`, `Action.ShowInFinder` | ✅ | Action panels load lazily when an item is selected |
| `useNavigation` (`push`/`pop`) | ✅ | |
| `showToast` / `Toast`, `showHUD`, `closeMainWindow`, `popToRoot`, `clearSearchBar` | ✅ | |
| `getPreferenceValues`, `openExtensionPreferences`, `openCommandPreferences` | ✅ | `password` preferences are stored in the macOS Keychain |
| `LocalStorage`, `Cache` | ✅ | Per extension, local only |
| `Clipboard` (`copy`, `paste`, `readText`) | ✅ | |
| `open`, `showInFinder`, `trash`, `getApplications`, `getDefaultApplication`, `getFrontmostApplication` | ✅ | |
| `environment`, `LaunchType`, command `arguments` | ✅ | |
| `Icon`, `Color`, `Image`, `Keyboard` shortcuts | ✅ | Unknown icons fall back to a generic symbol |
| `confirmAlert` / `Alert` | ⚠️ | Planned; until then treat as "confirmed" only after testing |
| `Form` | ⚠️ | Planned for a later phase — avoid in new plugins; use `List` + actions |
| `Grid` | ⚠️ | Planned for a later phase — use `List` with `List.Item.Detail` instead |
| `getSelectedText`, `getSelectedFinderItems` | ⚠️ | Planned |
| `OAuth` (PKCE) | ⚠️ | Planned; prefer personal access tokens in a `password` preference |
| `updateCommandMetadata`, `launchCommand` | ❌ | `launchCommand` throws |
| `MenuBarExtra` (`mode: "menu-bar"`) | ❌ | Not supported — convert to a `view` command |
| `AI` | ❌ | Not supported — call your own LLM API with a preference token if needed |
| `BrowserExtension`, `WindowManagement` | ❌ | Not supported on krnr |
| Background `interval` commands | ❌ | Not supported (battery policy) — run on demand |

`@raycast/utils`: bundled with the plugin, so all hooks work as long as the underlying API is
supported: `useFetch`, `usePromise`, `useCachedPromise`, `useCachedState`, `useLocalStorage`,
`showFailureToast`, `getFavicon`, `runAppleScript`, `useExec`. Not available: `useAI`,
`withAccessToken`/`OAuthService` (until OAuth lands), `useFrecencySorting` works (uses LocalStorage).

Any symbol that is not in the runtime throws `'<name>' from @raycast/api is not supported` at the
moment it is used — the headless test catches this.

## 7. Replacement recipes

| If the extension uses … | Do this |
|---|---|
| `MenuBarExtra` | New `view` command showing the same data as a `List` |
| `Form` to collect a query | `List` with `onSearchTextChange` + actions; or command `arguments` in `package.json` |
| `Form` to create/edit records | Keep it (works in Raycast) but add a `List`-based fallback command for krnr; mark in report |
| `Grid` | `List` with `isShowingDetail` and an image in `List.Item.Detail` markdown |
| `AI.ask` | `fetch` to your LLM endpoint, token in a `password` preference |
| `OAuth.PKCEClient` | Personal access token (`password` preference) — Jira/Confluence/GitHub all support it |
| `launchCommand` | Inline the target command's view via `Action.Push` |
| `interval` background refresh | Fetch on open with `useCachedPromise` (shows cached data instantly) |
| Native Node addons (`*.node`), `child_process` to Raycast-only CLIs | Remove or replace with HTTP/pure JS |

## 8. Rules

- **Secrets:** never hard-code tokens, URLs with credentials, or company hostnames in source.
  Use preferences (`password` for secrets). Never print secrets in logs or test output.
- **Corporate network:** if the plugin talks to internal hosts, keep hostnames in preferences
  so the same build works for colleagues.
- **No telemetry**, no calls to third-party services the user didn't ask for.
- **Performance:** search with `throttle`, fetch only when `query.length >= 2`, use
  `keepPreviousData`. krnr Dock shows results while typing — avoid one request per keystroke.
- **Licensing:** plugins you write for the user are theirs. When adapting a public Raycast store
  extension (MIT), keep its license and author fields.
- **Don't modify** krnr Extensions' runtime to make a plugin work; adapt the plugin and report
  missing runtime features to the user instead.

## 9. Definition of done

- [ ] `build-extension.mjs` succeeds without warnings about missing entries
- [ ] Every command passes `test-host.mjs` without `CRASH` / `not supported`
- [ ] View commands render the expected items for a realistic search (`--search … --wait 3000`)
- [ ] The main action of the first item works (`--action "<title>"`)
- [ ] No secrets in source, logs, or `krnr-dist/`
- [ ] Short report to the user: changes, degraded features, required preferences

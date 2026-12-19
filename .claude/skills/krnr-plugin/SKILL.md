---
name: krnr-plugin
description: Create a new plugin or migrate an existing Raycast extension so it runs in krnr Extensions / krnr Dock. Use when asked to build, port, migrate, test or install a krnr plugin or Raycast extension for krnr Dock.
---

# krnr plugin (create / migrate)

1. Read `docs/AGENT-PLUGIN-GUIDE.md` in the krnr-extensions repo completely before editing anything.
   If the repo is not available, ask the user for that file — it is self-contained.
2. Follow its workflow exactly: inventory → compatibility check (support matrix) → build with
   `runtime/tools/build-extension.mjs` → headless test with `runtime/tools/test-host.mjs` → install
   with `--install` → report.
3. Keep the diff minimal and Raycast-compatible; never hard-code secrets or company hostnames —
   use preferences (`password` for tokens).
4. Finish with the "Definition of done" checklist from the guide and report changes, degraded
   features and required preferences to the user.

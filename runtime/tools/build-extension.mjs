#!/usr/bin/env node
// Baut eine Raycast-kompatible Erweiterung (Quellordner mit package.json) in das Format,
// das krnr Extensions lädt: package.json + <befehl>.js je Befehl + assets/.
//
// Aufruf: node build-extension.mjs <quellordner> [--out <zielordner>] [--install] [--esbuild <pfad>]
//   --install   legt das Ergebnis direkt in ~/Library/Application Support/krnr Extensions/extensions/<name>/
//
// Voraussetzung im Quellordner: `npm install` (bzw. `npm ci`) ist gelaufen – Abhängigkeiten wie
// @raycast/utils werden mitgebündelt. @raycast/api, react und react/jsx-runtime stellt die Laufzeit.

import { existsSync, mkdirSync, readFileSync, rmSync, cpSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";

const args = process.argv.slice(2);
const flag = (name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const src = args[0] && !args[0].startsWith("--") ? resolve(args[0]) : undefined;
if (!src) {
	console.error("Aufruf: build-extension.mjs <quellordner> [--out <zielordner>] [--install] [--esbuild <pfad>]");
	process.exit(64);
}

const manifestPath = join(src, "package.json");
if (!existsSync(manifestPath)) fail(`package.json fehlt in ${src}`);
const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
const name = manifest.name;
if (!name || !/^[a-z0-9][a-z0-9-_.]*$/i.test(name)) fail(`Ungültiger Name in package.json: ${name}`);
if (!Array.isArray(manifest.commands) || manifest.commands.length === 0) fail("package.json hat keine \"commands\"");

const installDir = join(homedir(), "Library", "Application Support", "krnr Extensions", "extensions", name);
const out = args.includes("--install") ? installDir : resolve(flag("--out") ?? join(src, "krnr-dist"));

// esbuild: ausdrücklich angegeben, aus dem Quellordner oder aus der krnr-Laufzeit.
function findEsbuild() {
	const explicit = flag("--esbuild");
	// relativ zum Aufrufort, nicht zum Quellordner (esbuild läuft mit cwd = Quellordner)
	if (explicit) return resolve(explicit);
	const candidates = [
		join(src, "node_modules", ".bin", "esbuild"),
		join(dirname(fileURLToPath(import.meta.url)), "..", "vendor", "extension-manager", "node_modules", ".bin", "esbuild"),
	];
	for (const c of candidates) if (existsSync(c)) return c;
	try {
		return createRequire(join(src, "package.json")).resolve("esbuild/bin/esbuild");
	} catch {
		fail("esbuild nicht gefunden – im Quellordner `npm install --save-dev esbuild` ausführen oder --esbuild angeben");
	}
}

function entryFor(command) {
	for (const ext of ["tsx", "ts", "jsx", "js"]) {
		const file = join(src, "src", `${command.name}.${ext}`);
		if (existsSync(file)) return file;
	}
	fail(`Einstiegsdatei für Befehl "${command.name}" fehlt (erwartet src/${command.name}.tsx|ts|jsx|js)`);
}

function fail(message) {
	console.error(`✗ ${message}`);
	process.exit(1);
}

const esbuild = findEsbuild();
rmSync(out, { recursive: true, force: true });
mkdirSync(out, { recursive: true });

for (const command of manifest.commands) {
	const entry = entryFor(command);
	const outfile = join(out, `${command.name}.js`);
	execFileSync(esbuild, [
		entry, "--bundle", "--platform=node", "--target=node22", "--format=cjs", "--jsx=automatic",
		"--external:@raycast/api", "--external:react", "--external:react/jsx-runtime",
		"--log-level=warning", `--outfile=${outfile}`,
	], { stdio: "inherit", cwd: src });
	console.log(`✓ ${command.name} (${command.mode ?? "view"}) → ${outfile}`);
}

writeFileSync(join(out, "package.json"), JSON.stringify(manifest, null, 2));
if (existsSync(join(src, "assets"))) cpSync(join(src, "assets"), join(out, "assets"), { recursive: true });
console.log(`✓ ${manifest.title ?? name}: ${manifest.commands.length} Befehl(e) → ${out}`);

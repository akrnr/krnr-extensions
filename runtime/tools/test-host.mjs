#!/usr/bin/env node
// Test-Host: spielt die Rolle von krnr Extensions (Swift) gegenüber der Laufzeit,
// um das Protokoll ohne Mac zu prüfen. Lädt einen Befehl, beantwortet die API-Aufrufe
// minimal, hält den Render-Baum nach und löst optional eine Aktion aus.
//
// Aufruf: node test-host.mjs <runtime.js> <extension-dir> <command>
//           [--search <text>] [--action <titel>] [--pref name=wert]… [--arg name=wert]… [--wait <ms>]
// <extension-dir> ist ein gebauter Ordner (build-extension.mjs): package.json + <command>.js

import { spawn } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [runtime, extDir, command] = process.argv.slice(2);
const argValue = (flag) => { const i = process.argv.indexOf(flag); return i >= 0 ? process.argv[i + 1] : undefined; };
const actionTitle = argValue("--action");
const searchText = argValue("--search");
const waitMs = Number(argValue("--wait") ?? 800);
const pairs = (flag) => Object.fromEntries(process.argv.flatMap((v, i) => (v === flag && process.argv[i + 1] ? [process.argv[i + 1]] : []))
	.map((kv) => { const at = kv.indexOf("="); return [kv.slice(0, at), kv.slice(at + 1)]; }));
const manifest = JSON.parse((await import("node:fs")).readFileSync(join(extDir, "package.json"), "utf8"));
const commandInfo = (manifest.commands ?? []).find((c) => c.name === command);
if (!commandInfo) { console.error(`Befehl "${command}" fehlt in package.json`); process.exit(1); }
const modeMap = { view: "View", "no-view": "NoView", "menu-bar": "NoView" };
const mode = modeMap[commandInfo.mode ?? "view"] ?? "View";
// Voreinstellungen aus dem Manifest (default), überschrieben mit --pref
const preferences = Object.fromEntries([...(manifest.preferences ?? []), ...(commandInfo.preferences ?? [])]
	.map((p) => [p.name, p.default ?? (p.type === "checkbox" ? false : "")]));
Object.assign(preferences, pairs("--pref"));
const missing = [...(manifest.preferences ?? []), ...(commandInfo.preferences ?? [])].filter((p) => p.required && !preferences[p.name]);
if (missing.length) console.log(`[host] Warnung: Pflicht-Einstellungen fehlen: ${missing.map((p) => p.name).join(", ")} (mit --pref name=wert setzen)`);

const child = spawn(process.execPath, [runtime], { stdio: ["pipe", "pipe", "inherit"] });
let buffer = Buffer.alloc(0);
let nextId = 1;
const pending = new Map();
const tree = new Map(); // id -> props
const children = new Map(); // id -> [ids]
const log = (...a) => console.log("[host]", ...a);

function send(msg) {
	const data = Buffer.from(JSON.stringify(msg));
	const header = Buffer.alloc(4);
	header.writeUInt32BE(data.length);
	child.stdin.write(Buffer.concat([header, data]));
}
function request(method, params) {
	const id = nextId++;
	send({ jsonrpc: "2.0", id, method, params });
	return new Promise((resolve, reject) => pending.set(id, { resolve, reject }));
}

let session;
let viewRoot = 0;
const storage = new Map();

function replyToExtension(id, result) {
	request("Manager/messageExtension", { session_id: session, payload: JSON.stringify({ jsonrpc: "2.0", id, result }) });
}
function notifyExtension(method, params) {
	request("Manager/messageExtension", { session_id: session, payload: JSON.stringify({ jsonrpc: "2.0", method, params }) });
}

function applyBatch(batch) {
	for (const id of batch.removed) { tree.delete(id); children.delete(id); }
	for (const [id, props] of batch.nodes) tree.set(id, props);
	for (const [id, kids] of batch.children) children.set(id, kids);
	if (batch.views?.length) viewRoot = batch.views[batch.views.length - 1].root;
}

function dump(id, depth = 0) {
	const p = tree.get(id) ?? {};
	const { $t, ...rest } = p;
	const shown = Object.entries(rest).filter(([, v]) => typeof v !== "object" || v === null).map(([k, v]) => `${k}=${JSON.stringify(v)}`).join(" ");
	console.log("  ".repeat(depth) + ($t ?? `#${id}`) + (shown ? " " + shown : ""));
	for (const c of children.get(id) ?? []) dump(c, depth + 1);
}

function findNode(pred) {
	for (const [id, p] of tree) if (pred(p)) return [id, p];
	return undefined;
}

async function handleExtensionMessage(raw) {
	const msg = JSON.parse(raw);
	if (msg.id === undefined || !msg.method) return;
	const p = msg.params ?? {};
	switch (msg.method) {
		case "UI/render": {
			const batch = JSON.parse(p.json);
			applyBatch(batch);
			log(`render: ${batch.nodes.length} Knoten, Ansichten ${JSON.stringify(batch.views)}`);
			replyToExtension(msg.id, null);
			break;
		}
		case "UI/showToast": log(`Toast (${p.style}): ${p.title} ${p.message ?? ""}`); replyToExtension(msg.id, null); break;
		case "UI/showHud": log(`HUD: ${p.text}`); replyToExtension(msg.id, null); break;
		case "Storage/get": replyToExtension(msg.id, storage.get(p.key) ?? null); break;
		case "Storage/set": storage.set(p.key, p.value); log(`Storage ${p.key}=${JSON.stringify(p.value)}`); replyToExtension(msg.id, null); break;
		case "Storage/list": replyToExtension(msg.id, Object.fromEntries(storage)); break;
		case "Clipboard/copy": log(`Clipboard: ${JSON.stringify(p.content)}`); replyToExtension(msg.id, null); break;
		case "Application/open": log(`Öffnen: ${p.target}${p.appId ? ` mit ${p.appId}` : ""}`); replyToExtension(msg.id, null); break;
		case "UI/closeMainWindow": log("Fenster schließen"); replyToExtension(msg.id, null); break;
		case "UI/pushView": log("Ansicht geöffnet (push)"); replyToExtension(msg.id, null); break;
		case "UI/popView": log("Ansicht geschlossen (pop)"); replyToExtension(msg.id, null); break;
		default: log(`(vom Test-Host nicht umgesetzt) ${msg.method} ${JSON.stringify(p).slice(0, 120)}`); replyToExtension(msg.id, null);
	}
}

child.stdout.on("data", (chunk) => {
	buffer = Buffer.concat([buffer, chunk]);
	while (buffer.length >= 4) {
		const len = buffer.readUInt32BE(0);
		if (buffer.length - 4 < len) break;
		const msg = JSON.parse(buffer.subarray(4, 4 + len).toString("utf8"));
		buffer = buffer.subarray(4 + len);
		if (msg.id !== undefined && !msg.method) {
			const h = pending.get(msg.id);
			if (h) { pending.delete(msg.id); msg.error ? h.reject(msg.error) : h.resolve(msg.result); }
		} else if (msg.method === "Manager/extensionMessage") {
			handleExtensionMessage(msg.params.payload);
		} else if (msg.method === "Manager/extensionCrash") {
			log("CRASH:", msg.params.reason);
		}
	}
});

const support = mkdtempSync(join(tmpdir(), "krnr-ext-"));
const load = await request("Manager/load", {
	opts: {
		mode, env: "Production", vicinae_path: support, entrypoint: join(extDir, `${command}.js`),
		is_raycast: true, command_name: command, extension_id: manifest.name, extension_name: manifest.name,
		owner_or_author_name: manifest.owner ?? manifest.author ?? "", arguments: pairs("--arg"), preferences, launch_context: {},
		launch_type: "User", capabilities: { browserExtension: false, windowManagement: false, wallpaper: false, fileSearch: false },
	},
});
session = load.session_id;
log("Sitzung", session);
const ready = await request("Manager/ready", { session_id: session });
log("ready", JSON.stringify(ready));

await new Promise((r) => setTimeout(r, waitMs));
console.log("\n--- Render-Baum ---");
dump(viewRoot);

if (searchText !== undefined) {
	const list = findNode((p) => p.$t === "list");
	const handler = list?.[1]?.onSearchTextChange;
	log(`Suche "${searchText}" → Handler ${handler}`);
	if (handler) notifyExtension("EventCore/handlerActivated", { id: handler, args: [searchText] });
	await new Promise((r) => setTimeout(r, 600));
	console.log("\n--- Render-Baum nach Suche ---");
	dump(viewRoot);
}

if (actionTitle) {
	// Aktionen des ersten Eintrags laden (wie beim Auswählen eines Eintrags)
	const deferred = findNode((p) => p.$t === "deferred");
	if (deferred) {
		log(`Aktionen laden → ${deferred[1].onMount}`);
		notifyExtension("UI/deferredRequested", { mount: [deferred[1].onMount], release: [] });
		await new Promise((r) => setTimeout(r, 500));
		console.log("\n--- Render-Baum mit Aktionen ---");
		dump(viewRoot);
	}
	const action = findNode((p) => p.$t?.startsWith("action") && p.title === actionTitle);
	const handler = action?.[1]?.onAction;
	log(`Aktion "${actionTitle}" → Handler ${handler}`);
	if (handler) notifyExtension("EventCore/handlerActivated", { id: handler, args: [] });
	await new Promise((r) => setTimeout(r, 600));
}

child.kill();
process.exit(0);

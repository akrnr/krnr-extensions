#!/usr/bin/env python3
"""Ende-zu-Ende-Test der Brücke: verhält sich wie krnr Dock.

Startet nichts selbst – erwartet laufendes "krnr Extensions" und den Pfad einer gebauten
Demo-Erweiterung. Prüft: hello, installFolder, catalog, launch → view, search, select → Aktionen,
action → toast, back/close.
"""
import json, os, socket, sys, time

SOCK = os.path.expanduser("~/Library/Application Support/krnr Extensions/bridge.sock")
demo = sys.argv[1]

for _ in range(50):
    if os.path.exists(SOCK):
        break
    time.sleep(0.2)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(SOCK)
s.settimeout(30)
buf = b""
next_id = 1
events = []

def read_message():
    global buf
    while b"\n" not in buf:
        chunk = s.recv(65536)
        if not chunk:
            raise SystemExit("Verbindung geschlossen")
        buf += chunk
    line, buf = buf.split(b"\n", 1)
    return json.loads(line)

def call(method, **params):
    global next_id
    rid = next_id
    next_id += 1
    s.sendall((json.dumps({"id": rid, "method": method, "params": params}) + "\n").encode())
    while True:
        msg = read_message()
        if msg.get("id") == rid:
            if "error" in msg:
                raise SystemExit(f"{method}: {msg['error']}")
            return msg.get("result")
        events.append(msg)

def wait_event(name, pred=lambda p: True, timeout=15):
    deadline = time.time() + timeout
    while time.time() < deadline:
        for i, e in enumerate(events):
            if e.get("event") == name and pred(e["params"]):
                return events.pop(i)["params"]
        try:
            events.append(read_message())
        except socket.timeout:
            break
    raise SystemExit(f"Ereignis {name} kam nicht")

def walk(node):
    yield node
    for c in node.get("children", []):
        yield from walk(c)

print("hello:", call("hello", client="bridge-test"))
print("install:", call("installFolder", path=demo))
cat = call("catalog")
cmds = [c["id"] for e in cat["extensions"] for c in e["commands"]]
print("Befehle:", cmds)
assert "krnr-demo/index" in cmds
call("setPreference", extension="krnr-demo", name="token", value="geheim")
prefs = call("preferences", extension="krnr-demo")
assert prefs["values"]["token"] == {"isSet": True}, prefs["values"]

session = call("launch", command="krnr-demo/index")["session"]
view = wait_event("view", lambda p: any(n["type"] == "list-item" for n in walk(p["view"])))["view"]
items = [n for n in walk(view) if n["type"] == "list-item"]
print("Einträge:", [i["props"]["title"] for i in items])
assert len(items) == 3

call("search", session=session, text="lap")
view = wait_event("view", lambda p: len([n for n in walk(p["view"]) if n["type"] == "list-item"]) == 1)["view"]
item = [n for n in walk(view) if n["type"] == "list-item"][0]
print("nach Suche:", item["props"]["title"])

call("select", session=session, item=item["id"])
view = wait_event("view", lambda p: any(n["type"] == "action" for n in walk(p["view"])))["view"]
actions = {n["props"]["title"]: n["props"]["onAction"] for n in walk(view) if n["type"] == "action"}
print("Aktionen:", list(actions))

call("action", session=session, handler=actions["Toast"], args=[])
toast = wait_event("toast")
print("Toast:", toast["title"])
assert toast["title"] == "Gewählt: Laptop LT-0042"

print("back:", call("back", session=session))
wait_event("sessionEnded")
print("✅ Brücke Ende-zu-Ende ok")

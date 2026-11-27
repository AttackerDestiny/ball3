#!/usr/bin/env python3
"""Build and publish the owner's private, automatic role loader URLs."""
import argparse
import hashlib
import json
from pathlib import Path
import secrets
import tempfile
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from build import ROOT, bundle
from supabase_admin import cli, quote


def lua_string(value):
    # Settings contain ASCII URL/key/role values only, no shell interpolation.
    return json.dumps(value, ensure_ascii=True)


def long_string(value):
    equals = "="
    while "]" + equals + "]" in value:
        equals += "="
    return "[" + equals + "[\n" + value + "]" + equals + "]"


def render(role, settings):
    source = bundle(role)
    installer = (ROOT / "src/installer.lua").read_text()
    build_id = hashlib.sha256((source + installer + settings["url"]).encode()).hexdigest()[:20]
    fields = ", ".join(name + "=" + lua_string(settings[name])
                       for name in ("role", "url", "key", "setupKey"))
    return ("-- Vichop private automatic " + role + " loader.\n"
            "local source = " + long_string(source) + "\n"
            "local install = (function()\n" + installer + "\nend)()\n"
            "local config, reason = install({" + fields + "}, source, " + lua_string(build_id) + ")\n"
            "if not config then return reason end\n"
            "local run, failure = loadstring(source, 'Vichop/" + role + "')\n"
            "assert(run, failure)\nreturn run()\n")


def storage_request(url, admin_key, method, body=None, content_type="application/json"):
    headers = {"apikey": admin_key, "Authorization": "Bearer " + admin_key,
               "Content-Type": content_type, "x-upsert": "true", "cache-control": "0"}
    request = Request(url, data=body, headers=headers, method=method)
    try:
        with urlopen(request, timeout=30) as response:
            return response.status
    except HTTPError as error:
        # Never print response bodies or key-bearing request objects.
        if method == "POST" and error.code in (400, 409):
            data = error.read()
            if b"already exists" in data or b"Duplicate" in data:
                return error.code
        raise SystemExit("Loader storage request failed: HTTP " + str(error.code))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project-ref", required=True)
    parser.add_argument("--publish", action="store_true")
    args = parser.parse_args()
    directory = ROOT / ".local/loaders"
    directory.mkdir(parents=True, exist_ok=True)
    directory.chmod(0o700)
    state_path = directory / "installation.json"
    if state_path.exists():
        state = json.loads(state_path.read_text())
        if state["projectRef"] != args.project_ref:
            raise SystemExit("Existing loaders belong to a different project")
    else:
        state = {"projectRef": args.project_ref, "roles": {role: {
            "setupKey": secrets.token_urlsafe(48), "path": secrets.token_hex(24) + "/" + role + ".lua"
        } for role in ("searcher", "killer")}}
        # Save before any remote mutation: republishing keeps the same owner URLs.
        state_path.write_text(json.dumps(state, indent=2) + "\n")
        state_path.chmod(0o600)
    keys = cli("projects", "api-keys", "--remote=" + args.project_ref)
    if isinstance(keys, dict):
        keys = keys.get("api_keys", keys.get("keys", []))
    public_key = next((key.get("api_key") or key.get("key") for key in keys
                       if key.get("type") == "publishable"), None)
    admin_key = next((key.get("api_key") or key.get("key") for key in keys
                      if key.get("name") == "service_role"), None)
    if not public_key or (args.publish and not admin_key):
        raise SystemExit("Required project keys unavailable")
    base = "https://" + args.project_ref + ".supabase.co"
    links = {}
    statements = []
    for role, private in state["roles"].items():
        settings = {"role": role, "url": base, "key": public_key, "setupKey": private["setupKey"]}
        output = directory / (role + ".lua")
        output.write_text(render(role, settings))
        output.chmod(0o600)
        digest = hashlib.sha256(private["setupKey"].encode()).hexdigest()
        statements.append("insert into vichop.installations(role,key_hash) values ("
                          + quote(role) + "," + quote(digest) + ") on conflict(role) do update "
                          "set key_hash=excluded.key_hash;")
        links[role] = base + "/storage/v1/object/public/vichop-loaders/" + private["path"]
        (directory / (role + "_loadstring.lua")).write_text(
            "loadstring(game:HttpGet(" + lua_string(links[role] + "?v=") + " .. os.time()))()\n")
        (directory / (role + "_loadstring.lua")).chmod(0o600)
    if args.publish:
        with tempfile.TemporaryDirectory(prefix="vichop-setup-") as temporary:
            sql = Path(temporary) / "installations.sql"
            sql.write_text("\n".join(statements))
            cli("db", "query", "--remote=" + args.project_ref, "--file", str(sql), "--yes")
        storage_request(base + "/storage/v1/bucket", admin_key, "POST",
                        json.dumps({"id": "vichop-loaders", "name": "vichop-loaders", "public": True}).encode())
        for role, private in state["roles"].items():
            storage_request(base + "/storage/v1/object/vichop-loaders/" + private["path"],
                            admin_key, "POST", (directory / (role + ".lua")).read_bytes(), "text/plain")
            with urlopen(links[role] + "?v=" + str(time.time_ns()), timeout=30) as response:
                if response.read() != (directory / (role + ".lua")).read_bytes():
                    raise SystemExit("Published loader verification failed: " + role)
            print("Published and verified " + role + " loader")
    (directory / "links.json").write_text(json.dumps(links, indent=2) + "\n")
    (directory / "links.json").chmod(0o600)
    print("Private paste-ready loaders: " + str(directory))


if __name__ == "__main__":
    main()

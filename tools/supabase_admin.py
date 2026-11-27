#!/usr/bin/env python3
"""Deploy the SQL gateway or provision a private cloudphone configuration."""
import argparse
import hashlib
import json
from pathlib import Path
import secrets
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def cli(*args):
    result = subprocess.run(["npx", "--yes", "supabase", *args, "--agent", "no",
                             "--output-format", "text", "-o", "json"],
                            cwd=ROOT, capture_output=True, text=True)
    if result.returncode:
        raise SystemExit(result.stderr.strip() or "Supabase CLI failed")
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError:
        raise SystemExit("Unexpected CLI response; no credentials were printed.")


def quote(value):
    return "'" + value.replace("'", "''") + "'"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("deploy", "device"))
    parser.add_argument("--project-ref", required=True)
    parser.add_argument("--label")
    parser.add_argument("--role", choices=("searcher", "killer"))
    parser.add_argument("--output", type=Path)
    parser.add_argument("--migration", help="Apply one named migration to an existing backend")
    args = parser.parse_args()
    if args.action == "deploy":
        directory = ROOT / "supabase/migrations"
        paths = [directory / Path(args.migration).name] if args.migration else sorted(directory.glob("*.sql"))
        for path in paths:
            if not path.is_file():
                raise SystemExit("Migration does not exist: " + path.name)
            cli("db", "query", "--remote=" + args.project_ref, "--file", str(path), "--yes")
            print("Applied " + path.name)
        return
    if not args.label or not args.role or not args.output:
        parser.error("device requires --label, --role and --output (a private JSON path)")
    if args.output.exists():
        raise SystemExit("Output already exists; choose a new path to provision another device.")
    token = secrets.token_urlsafe(48)
    token_hash = hashlib.sha256(token.encode()).hexdigest()
    keys = cli("projects", "api-keys", "--remote=" + args.project_ref)
    if isinstance(keys, dict):
        keys = keys.get("api_keys", keys.get("keys", []))
    key = next((item.get("api_key") or item.get("key") for item in keys
                if item.get("type") == "publishable" or item.get("name") == "publishable"), None)
    if not key:
        key = next((item.get("api_key") or item.get("key") for item in keys if item.get("name") == "anon"), None)
    if not key:
        raise SystemExit("No public/publishable API key available; create one in the project settings.")
    # Only the digest enters the SQL query and its management audit history.
    sql = ("insert into vichop.devices(label,role,token_hash) values (" + quote(args.label) + ","
           + quote(args.role) + "," + quote(token_hash) + ") returning id,label,role;")
    with tempfile.TemporaryDirectory(prefix="vichop-provision-") as directory:
        path = Path(directory) / "device.sql"
        path.write_text(sql)
        cli("db", "query", "--remote=" + args.project_ref, "--file", str(path), "--yes")
    config = {"url": "https://" + args.project_ref + ".supabase.co", "key": key,
              "token": token, "role": args.role, "scanSeconds": 1, "pollSeconds": 1,
              "queueOnTeleport": True}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(config, indent=2) + "\n")
    args.output.chmod(0o600)
    print("Provisioned " + args.label + " (" + args.role + "); private configuration: " + str(args.output))


if __name__ == "__main__":
    main()

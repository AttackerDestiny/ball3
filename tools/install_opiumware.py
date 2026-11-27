#!/usr/bin/env python3
"""Install the local Mac test dispatcher's queue-free autoexecute path."""
from pathlib import Path
import argparse
import re

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, default=Path.home() / "Opiumware")
    parser.add_argument("--isolate-mcp-user-id", help="Mac diagnostic: omit MCP transport for this Roblox account")
    parser.add_argument("--restore-mcp", action="store_true", help="Restore the backed-up MCP autoexecute file")
    args = parser.parse_args()
    autoexec, workspace = args.directory / "autoexec", args.directory / "workspace"
    if not autoexec.is_dir() or not workspace.is_dir():
        raise SystemExit("Opiumware autoexec/workspace directories were not found")
    source = (ROOT / "src/installer.lua").read_text()
    match = re.search(r"local dispatcher = \[==\[(.*?)\]==\]", source, re.S)
    if not match:
        raise SystemExit("Installer dispatcher source was not found")
    dispatcher = match.group(1)
    destination = autoexec / "vichop.lua"
    if destination.exists() and destination.read_text() != dispatcher:
        backup = ROOT / ".local/diagnostics/vichop-autoexec-previous.lua"
        backup.parent.mkdir(parents=True, exist_ok=True)
        backup.write_bytes(destination.read_bytes())
    destination.write_text(dispatcher)
    if destination.read_text() != dispatcher:
        raise SystemExit("Local autoexecute verification failed")
    # The executor blocks ../autoexec access; this marker is created only after
    # the host has checked the matching source in the actual autoexecute folder.
    marker = workspace / "vichop_autoexec_installed.lua"
    marker.write_text(dispatcher)
    if marker.read_text() != dispatcher:
        raise SystemExit("Local autoexecute marker verification failed")
    if args.isolate_mcp_user_id or args.restore_mcp:
        if args.isolate_mcp_user_id and args.restore_mcp:
            parser.error("Choose MCP isolation or restoration")
        connector = autoexec / "roblox-executor-mcp.lua"
        backup = ROOT / ".local/diagnostics/roblox-executor-mcp-original.lua"
        if not connector.is_file():
            raise SystemExit("MCP autoexecute file was not found")
        if args.restore_mcp:
            if not backup.is_file():
                raise SystemExit("No MCP autoexecute backup exists")
            connector.write_bytes(backup.read_bytes())
            print("Restored the original MCP autoexecute file")
        else:
            user_id = args.isolate_mcp_user_id
            if not user_id.isdigit() or len(user_id) > 20 or int(user_id) < 1:
                parser.error("Roblox user ID must be a positive integer")
            if not backup.exists():
                backup.parent.mkdir(parents=True, exist_ok=True)
                backup.write_bytes(connector.read_bytes())
            guard = ("-- Vichop Mac diagnostic: isolate only this account from MCP transport.\n"
                     "if game.PlaceId == 1537690962 then\n"
                     "    local players = game:GetService('Players')\n"
                     "    local deadline = os.clock() + 30\n"
                     "    while not players.LocalPlayer and os.clock() < deadline do task.wait(0.1) end\n"
                     "    if players.LocalPlayer and players.LocalPlayer.UserId == " + user_id + " then return end\n"
                     "end\n")
            connector.write_text(guard + backup.read_text())
            print("Isolated MCP transport for Roblox account " + user_id)
    print("Installed and verified the local Opiumware autoexecute dispatcher")


if __name__ == "__main__":
    main()

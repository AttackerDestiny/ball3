#!/usr/bin/env python3
"""Install the local Mac test dispatcher's queue-free autoexecute path."""
from pathlib import Path
import argparse
import re

ROOT = Path(__file__).resolve().parents[1]
MCP_GUARD_HEADER = "-- Vichop Mac diagnostic: isolate selected accounts from MCP transport.\n"
MCP_GUARD_END = "-- End Vichop Mac diagnostic guard.\n"


def valid_user_id(value: str) -> str:
    if not value.isdigit() or len(value) > 20 or not 0 < int(value) <= 9007199254740991:
        raise ValueError("Roblox user ID must be a positive, exactly representable integer")
    return str(int(value))


def isolated_user_ids(source: bytes) -> set[str]:
    """Read only the known generated prefix, never IDs in the connector body."""
    text = source.decode("utf-8", errors="replace")
    if text.startswith(MCP_GUARD_HEADER) and MCP_GUARD_END in text:
        guard = text.split(MCP_GUARD_END, 1)[0]
        match = re.search(r"^    local excluded = \{(.*?)\}$", guard, re.M)
        if not match or not re.fullmatch(r"\[\d+\] = true(?:, \[\d+\] = true)*", match.group(1)):
            raise SystemExit("Existing MCP diagnostic guard is damaged; restore MCP before isolating again")
        return {valid_user_id(value) for value in re.findall(r"\[(\d+)\]", match.group(1))}
    legacy = re.match(
        r"\A-- Vichop Mac diagnostic: isolate only this account from MCP transport\.\r?\n"
        r"if game\.PlaceId == 1537690962 then\r?\n"
        r"    local players = game:GetService\('Players'\)\r?\n"
        r"    local deadline = os\.clock\(\) \+ 30\r?\n"
        r"    while not players\.LocalPlayer and os\.clock\(\) < deadline do task\.wait\(0\.1\) end\r?\n"
        r"    if players\.LocalPlayer and players\.LocalPlayer\.UserId == (\d+) then return end\r?\n"
        r"end\r?\n", text)
    return {valid_user_id(legacy.group(1))} if legacy else set()


def isolate_mcp(connector: Path, backup: Path, user_ids: list[str]) -> list[str]:
    ids = {valid_user_id(value) for value in user_ids}
    current = connector.read_bytes()
    ids.update(isolated_user_ids(current))
    ordered = sorted(ids, key=int)
    if not backup.exists():
        backup.parent.mkdir(parents=True, exist_ok=True)
        backup.write_bytes(current)
    excluded = ", ".join("[" + value + "] = true" for value in ordered)
    guard = (MCP_GUARD_HEADER
             + "if game.PlaceId == 1537690962 then\n"
             + "    local excluded = {" + excluded + "}\n"
             + "    local players = game:GetService('Players')\n"
             + "    local deadline = os.clock() + 30\n"
             + "    while not players.LocalPlayer and os.clock() < deadline do task.wait(0.1) end\n"
             + "    if players.LocalPlayer and excluded[players.LocalPlayer.UserId] then return end\n"
             + "end\n" + MCP_GUARD_END)
    connector.write_bytes(guard.encode("utf-8") + backup.read_bytes())
    return ordered


def restore_mcp(connector: Path, backup: Path) -> None:
    if not backup.is_file():
        raise SystemExit("No MCP autoexecute backup exists")
    connector.write_bytes(backup.read_bytes())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, default=Path.home() / "Opiumware")
    parser.add_argument("--isolate-mcp-user-id", action="append", default=[],
                        help="Mac diagnostic: omit MCP transport for this Roblox account; repeat for multiple accounts")
    parser.add_argument("--restore-mcp", action="store_true", help="Restore the backed-up MCP autoexecute file")
    args = parser.parse_args()
    if args.isolate_mcp_user_id and args.restore_mcp:
        parser.error("Choose MCP isolation or restoration")
    try:
        user_ids = [valid_user_id(value) for value in args.isolate_mcp_user_id]
    except ValueError as error:
        parser.error(str(error))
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
        connector = autoexec / "roblox-executor-mcp.lua"
        backup = ROOT / ".local/diagnostics/roblox-executor-mcp-original.lua"
        if not connector.is_file():
            raise SystemExit("MCP autoexecute file was not found")
        if args.restore_mcp:
            restore_mcp(connector, backup)
            print("Restored the original MCP autoexecute file")
        else:
            isolated = isolate_mcp(connector, backup, user_ids)
            print("Isolated MCP transport for Roblox accounts " + ", ".join(isolated))
    print("Installed and verified the local Opiumware autoexecute dispatcher")


if __name__ == "__main__":
    main()

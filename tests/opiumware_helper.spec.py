"""Regression checks use temporary fixtures and never access real autoexecute files."""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = spec_from_file_location("install_opiumware", ROOT / "tools/install_opiumware.py")
helper = module_from_spec(spec)
spec.loader.exec_module(helper)


class IsolationTests(unittest.TestCase):
    def setUp(self):
        self.temp = TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.connector = Path(self.temp.name) / "roblox-executor-mcp.lua"
        self.backup = Path(self.temp.name) / "backup/original.lua"
        self.original = b'-- original connector with CRLF\r\n_G.transport_started = true\r\n'
        self.connector.write_bytes(self.original)

    def assert_scoped_behavior(self):
        script = self.connector.read_text()
        # Execute the actual guard for both selected IDs, another account and
        # an unrelated place, with no Roblox client or real connector involved.
        harness = r'''
local source = io.open(arg[1], "r"):read("*a")
for _, test in ipairs({
    {1537690962, 8168935192, false}, {1537690962, 10877659532, false},
    {1537690962, 999, true}, {1234, 8168935192, true},
}) do
    local env = {_G = {}, game = {PlaceId = test[1]}, os = {clock = function() return 0 end}}
    env.game.GetService = function() return {LocalPlayer = {UserId = test[2]}} end
    assert(load(source, "isolated-connector", "t", env))()
    assert((env._G.transport_started == true) == test[3])
end
'''
        harness_path = Path(self.temp.name) / "test.lua"
        harness_path.write_text(harness)
        subprocess.run(["lua", str(harness_path), str(self.connector)], check=True, capture_output=True, text=True)
        self.assertIn("if game.PlaceId == 1537690962 then", script)

    def test_two_ids_are_isolated_and_original_bytes_restore_exactly(self):
        ids = helper.isolate_mcp(self.connector, self.backup, ["8168935192", "10877659532"])
        self.assertEqual(ids, ["8168935192", "10877659532"])
        self.assertEqual(self.backup.read_bytes(), self.original)
        self.assert_scoped_behavior()
        helper.restore_mcp(self.connector, self.backup)
        self.assertEqual(self.connector.read_bytes(), self.original)
        self.assertEqual(helper.isolated_user_ids(self.connector.read_bytes()), set())

    def test_repeated_calls_accumulate_ids_without_overwriting_original_backup(self):
        helper.isolate_mcp(self.connector, self.backup, ["8168935192"])
        helper.isolate_mcp(self.connector, self.backup, ["10877659532", "08168935192"])
        self.assertEqual(helper.isolated_user_ids(self.connector.read_bytes()), {"8168935192", "10877659532"})
        self.assertEqual(self.backup.read_bytes(), self.original)
        self.assertEqual(self.connector.read_bytes().count(self.original), 1)
        self.assert_scoped_behavior()
        helper.restore_mcp(self.connector, self.backup)
        helper.isolate_mcp(self.connector, self.backup, ["999"])
        self.assertEqual(helper.isolated_user_ids(self.connector.read_bytes()), {"999"})

    def test_existing_single_account_guard_is_migrated_without_losing_its_id(self):
        legacy = ("-- Vichop Mac diagnostic: isolate only this account from MCP transport.\n"
                  "if game.PlaceId == 1537690962 then\n"
                  "    local players = game:GetService('Players')\n"
                  "    local deadline = os.clock() + 30\n"
                  "    while not players.LocalPlayer and os.clock() < deadline do task.wait(0.1) end\n"
                  "    if players.LocalPlayer and players.LocalPlayer.UserId == 10877659532 then return end\n"
                  "end\n")
        self.backup.parent.mkdir(parents=True)
        self.backup.write_bytes(self.original)
        self.connector.write_bytes(legacy.encode() + self.original)
        helper.isolate_mcp(self.connector, self.backup, ["8168935192"])
        self.assertEqual(helper.isolated_user_ids(self.connector.read_bytes()), {"8168935192", "10877659532"})
        self.assertEqual(self.backup.read_bytes(), self.original)
        self.assert_scoped_behavior()

    def test_invalid_ids_fail_before_modifying_either_file(self):
        for value in ["-1", "0", "123 or true", "9007199254740992"]:
            with self.assertRaises(ValueError):
                helper.isolate_mcp(self.connector, self.backup, [value])
            self.assertEqual(self.connector.read_bytes(), self.original)
            self.assertFalse(self.backup.exists())


if __name__ == "__main__":
    unittest.main()

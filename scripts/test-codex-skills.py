"""Hermetic tests for the local Codex catalog installer."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().with_name("codex-skills.py")


class CodexSkillsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.temp = Path(temp.name)
        self.destination = self.temp / "skills"

    def run_tool(self, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            env=dict(os.environ, PATH=str(self.temp)),
            capture_output=True, text=True,
        )

    def link(self, *args):
        return self.run_tool("link", "--destination", str(self.destination), *args)

    def test_dry_run(self):
        result = self.link("--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("would link", result.stdout)
        self.assertFalse(self.destination.exists())

    def test_install_and_repeat_without_codex(self):
        result = self.link()
        self.assertEqual(result.returncode, 0, result.stderr)
        source = SCRIPT.parents[1] / "skills"
        expected = {entry.parent for entry in source.glob("*/SKILL.md")}
        links = list(self.destination.iterdir())
        self.assertTrue(all(link.is_symlink() for link in links))
        self.assertEqual({link.resolve() for link in links}, expected)
        result = self.link()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count("current "), len(expected))

    def test_dangling_link_conflict_leaves_destination_intact(self):
        self.destination.mkdir()
        conflict = self.destination / "recap"
        missing = self.temp / "missing"
        conflict.symlink_to(missing)
        result = self.link()
        self.assertEqual(result.returncode, 1)
        self.assertIn("conflict", result.stderr)
        self.assertEqual(list(self.destination.iterdir()), [conflict])
        self.assertEqual(conflict.readlink(), missing)

    def test_verify_skips_without_codex(self):
        result = self.run_tool("verify")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SKIP Codex discovery", result.stdout)

    def test_verify_rejects_a_disabled_skill_or_a_same_name_override(self):
        source = SCRIPT.parents[1] / "skills"
        skills = [
            {"name": f"sassy-dog:{path.parent.name}", "path": str(path), "enabled": True}
            for path in sorted(source.glob("*/SKILL.md"))
        ]
        fake_codex = self.temp / "codex"
        for scenario in ("all", "disabled", "override"):
            with self.subTest(scenario=scenario):
                entries = [skill.copy() for skill in skills]
                if scenario == "disabled":
                    entries[0]["enabled"] = False
                if scenario == "override":
                    entries[0]["path"] = str(self.temp / "SKILL.md")
                reply = json.dumps({"data": [{"skills": entries, "errors": []}]})
                fake_codex.write_text(
                    f"#!{sys.executable}\n"
                    "import json, sys\n"
                    "for line in sys.stdin:\n"
                    "    message = json.loads(line)\n"
                    "    if message.get('method') == 'initialize':\n"
                    "        print(json.dumps({'id': message['id'], 'result': {}}), flush=True)\n"
                    "    if message.get('method') == 'skills/list':\n"
                    f"        print(json.dumps({{'id': message['id'], 'result': json.loads({reply!r})}}), flush=True)\n"
                )
                fake_codex.chmod(0o755)
                result = self.run_tool("verify", "--cwd", str(self.temp))
                if scenario == "all":
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn("PASS Codex discovered", result.stdout)
                else:
                    self.assertEqual(result.returncode, 1)
                    self.assertIn(entries[0]["name"].split(":")[-1], result.stderr)


if __name__ == "__main__":
    unittest.main()

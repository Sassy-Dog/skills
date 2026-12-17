"""Hermetic tests for the local skill catalog installer."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import unittest.mock


SCRIPT = Path(__file__).resolve().with_name("codex-skills.py")


class CodexSkillsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.temp = Path(temp.name)
        self.destination = self.temp / "skills"
        self.home = self.temp / "home"
        self.home.mkdir()

    def run_tool(self, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            env=dict(os.environ, PATH=str(self.temp), HOME=str(self.home)),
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

    def unlink(self, *args):
        return self.run_tool("unlink", "--destination", str(self.destination), *args)

    def catalog_state(self):
        root = SCRIPT.parents[1] / "skills"
        return sorted(str(p.relative_to(root)) for p in root.rglob("*"))

    def test_unlink_dangling_symlink_outside_catalog_is_left(self):
        self.destination.mkdir()
        dangling = self.destination / "gone"
        dangling.symlink_to(self.temp / "missing")
        result = self.unlink()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"left {dangling}", result.stdout)
        self.assertNotIn("removed", result.stdout)
        self.assertTrue(dangling.is_symlink())

    def test_unlink_dangling_symlink_into_catalog_is_removed(self):
        self.destination.mkdir()
        renamed = self.destination / "old-name"
        renamed.symlink_to(SCRIPT.parents[1] / "skills" / "renamed-away-skill")
        result = self.unlink()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"removed {renamed}", result.stdout)
        self.assertFalse(renamed.is_symlink())

    def test_unlink_relative_symlink_into_catalog_is_removed(self):
        # The catalog is a sibling of the destination, so the target is "../repo/skills/alpha"
        # and only means something against the link's own directory.
        repo = self.scratch_repo()
        self.destination.mkdir()
        relative = self.destination / "alpha"
        relative.symlink_to("../repo/skills/alpha", target_is_directory=True)
        result = self.run_scratch(repo, "unlink", "--destination", str(self.destination))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"removed {relative}", result.stdout)
        self.assertFalse(relative.is_symlink())

    def test_unlink_symlink_to_catalog_root_is_left(self):
        self.destination.mkdir()
        root_link = self.destination / "everything"
        root_link.symlink_to(SCRIPT.parents[1] / "skills", target_is_directory=True)
        result = self.unlink()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"left {root_link}", result.stdout)
        self.assertNotIn("removed", result.stdout)
        self.assertTrue(root_link.is_symlink())

    def scratch_repo(self):
        # The tool finds its catalog from its own location, so a copy of it inside the scratch
        # directory has a private skills/ that a test may write beside and run against.
        repo = self.temp / "repo"
        (repo / "scripts").mkdir(parents=True)
        shutil.copy2(SCRIPT, repo / "scripts" / "codex-skills.py")
        for name in ("alpha", "beta"):
            (repo / "skills" / name).mkdir(parents=True)
            (repo / "skills" / name / "SKILL.md").write_text(f"---\nname: {name}\n---\n")
        return repo

    def run_scratch(self, repo, *args):
        return subprocess.run(
            [sys.executable, "-I", str(repo / "scripts" / "codex-skills.py"), *args],
            env=dict(os.environ, PATH=str(self.temp), HOME=str(self.home)),
            capture_output=True, text=True,
        )

    def test_unlink_same_prefix_sibling_of_the_catalog_is_left(self):
        repo = self.scratch_repo()
        sibling = repo / "skills-old" / "gamma"
        sibling.mkdir(parents=True)
        self.destination.mkdir()
        foreign = self.destination / "gamma"
        foreign.symlink_to(sibling, target_is_directory=True)
        ours = self.destination / "alpha"
        ours.symlink_to(repo / "skills" / "alpha", target_is_directory=True)
        result = self.run_scratch(repo, "unlink", "--destination", str(self.destination))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"left {foreign}", result.stdout)
        self.assertIn(f"removed {ours}", result.stdout)
        self.assertTrue(foreign.is_symlink())
        self.assertFalse(ours.is_symlink())

    def test_unlink_destination_is_the_catalog_removes_nothing(self):
        repo = self.scratch_repo()
        catalog = repo / "skills"
        before = sorted(str(p.relative_to(repo)) for p in repo.rglob("*"))
        result = self.run_scratch(repo, "unlink", "--destination", str(catalog))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("removed", result.stdout)
        self.assertEqual(result.stdout.count("left "), 2)
        self.assertEqual(sorted(str(p.relative_to(repo)) for p in repo.rglob("*")), before)

    def test_unlink_symlinked_destination_cleans_the_target_and_keeps_the_symlink(self):
        real = self.temp / "real-skills"
        self.assertEqual(self.run_tool("link", "--destination", str(real)).returncode, 0)
        self.destination.symlink_to(real, target_is_directory=True)
        result = self.unlink()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"removed {self.destination / 'recap'}", result.stdout)
        self.assertEqual(list(real.iterdir()), [])
        self.assertTrue(self.destination.is_symlink())

    @unittest.skipIf(hasattr(os, "geteuid") and os.geteuid() == 0, "root ignores directory modes")
    def test_unlink_unwritable_destination_fails_with_exit_one(self):
        self.assertEqual(self.link().returncode, 0)
        before = sorted(p.name for p in self.destination.iterdir())
        self.destination.chmod(0o555)
        self.addCleanup(self.destination.chmod, 0o755)
        result = self.unlink()
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL", result.stderr)
        self.assertEqual(sorted(p.name for p in self.destination.iterdir()), before)

    def test_unlink_removes_only_catalog_symlinks(self):
        self.assertEqual(self.link().returncode, 0)
        catalog_count = len(list(self.destination.iterdir()))
        before = self.catalog_state()
        real_dir = self.destination / "real-skill"
        real_dir.mkdir()
        regular = self.destination / "notes.txt"
        regular.write_text("keep")
        elsewhere = self.temp / "elsewhere"
        elsewhere.mkdir()
        foreign = self.destination / "foreign"
        foreign.symlink_to(elsewhere, target_is_directory=True)
        result = self.unlink()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count("removed "), catalog_count)
        self.assertEqual(
            {p.name for p in self.destination.iterdir()}, {"real-skill", "notes.txt", "foreign"})
        self.assertTrue(real_dir.is_dir() and regular.read_text() == "keep")
        self.assertEqual(foreign.readlink(), elsewhere)
        self.assertEqual(result.stdout.count("left "), 3)
        self.assertEqual(self.catalog_state(), before)

    def test_unlink_dry_run_changes_nothing(self):
        self.assertEqual(self.link().returncode, 0)
        before = sorted(p.name for p in self.destination.iterdir())
        result = self.unlink("--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("would remove", result.stdout)
        self.assertNotIn("removed ", result.stdout)
        self.assertEqual(sorted(p.name for p in self.destination.iterdir()), before)

    def test_unlink_missing_destination_is_a_no_op(self):
        result = self.unlink()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("nothing to unlink", result.stdout)
        self.assertFalse(self.destination.exists())

    def plugin_copy(self):
        (self.home / ".gemini/config/plugins/sassy-dog").mkdir(parents=True)

    def test_link_warns_for_both_agy_destinations_when_plugin_copy_exists(self):
        self.plugin_copy()
        for relative in (".agents/skills", ".gemini/config/skills"):
            destination = self.home / relative
            result = self.run_tool("link", "--destination", str(destination), "--dry-run")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("appear twice", result.stderr)
            self.assertIn("plugins.json", result.stderr)

    def test_link_default_destination_warns_and_still_links(self):
        self.plugin_copy()
        result = self.run_tool("link")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("appear twice", result.stderr)
        self.assertTrue((self.home / ".agents/skills").is_dir())

    def test_link_does_not_warn_without_plugin_copy_or_for_other_destinations(self):
        result = self.run_tool("link", "--destination", str(self.home / ".agents/skills"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("appear twice", result.stderr)
        self.plugin_copy()
        result = self.link()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("appear twice", result.stderr)

    def test_verify_skips_without_codex(self):
        result = self.run_tool("verify")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SKIP Codex discovery", result.stdout)

    def test_verify_skips_without_omp(self):
        result = self.run_tool("verify", "--harness", "omp")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SKIP OMP discovery", result.stdout)

    def test_all_harnesses_verify_independently(self):
        source = SCRIPT.parents[1]
        paths = sorted((source / "skills").glob("*/SKILL.md"))
        replies = {
            "copilot": json.dumps([
                {"name": p.parent.name, "path": str(p.parent), "enabled": True}
                for p in paths
            ]),
            "opencode": json.dumps([
                {"name": p.parent.name, "location": str(p)} for p in paths
            ]),
            "claude": json.dumps({
                "provides": {"skills": [f"sassy-dog:{p.parent.name}" for p in paths]},
            }),
        }
        for name, reply in replies.items():
            shim = self.temp / name
            shim.write_text(f"#!{sys.executable}\nprint({reply!r})\n")
            shim.chmod(0o755)
        skills = [{"name": p.parent.name} for p in paths]
        notification = {
            "jsonrpc": "2.0", "method": "session/update",
            "params": {"sessionId": "fixture", "update": {
                "sessionUpdate": "available_commands_update", "availableCommands": skills,
            }},
        }
        agy = self.temp / "agy"
        agy.write_text(
            f"#!{sys.executable}\n"
            "import json, sys\n"
            "assert sys.argv[1:] == ['acp']\n"
            "initialize = json.loads(input())\n"
            "assert initialize['jsonrpc'] == '2.0' and initialize['method'] == 'initialize'\n"
            "print(json.dumps({'id': initialize['id'], 'result': {}}), flush=True)\n"
            "start = json.loads(input())\n"
            "assert start['method'] == 'session/new'\n"
            f"print({json.dumps(notification)!r}, flush=True)\n"
            "print(json.dumps({'id': start['id'], 'result': {'sessionId': 'fixture'}}), flush=True)\n"
        )
        agy.chmod(0o755)
        args = ("verify", "--harness", "all", "--cwd", str(self.temp))
        result = self.run_tool(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        for harness in ("Copilot CLI", "OpenCode", "Antigravity CLI", "Claude Code"):
            self.assertIn(f"PASS {harness}", result.stdout)
        for harness in ("Codex", "OMP", "Pi", "OpenClaw", "Hermes Agent"):
            self.assertIn(f"SKIP {harness}", result.stdout)
        (self.temp / "copilot").write_text(f"#!{sys.executable}\nprint('[]')\n")
        result = self.run_tool(*args)
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL Copilot CLI", result.stderr)
        self.assertIn("PASS Claude Code", result.stdout)

    def fake_pi(self, reply):
        fake = self.temp / "pi"
        fake.write_text(
            f"#!{sys.executable}\n"
            "import json, sys\n"
            "assert sys.argv[1:] == ['--mode', 'rpc', '--no-session', '--no-extensions']\n"
            "for line in sys.stdin:\n"
            "    message = json.loads(line)\n"
            "    assert message['type'] == 'get_commands'\n"
            "    print(json.dumps({'id': 'other', 'type': 'response'}), flush=True)\n"
            f"    reply = json.loads({reply!r})\n"
            "    reply['id'] = message['id']\n"
            "    print(json.dumps(reply), flush=True)\n"
        )
        fake.chmod(0o755)

    def test_pi_checks_skill_commands_against_the_catalog_paths(self):
        source = SCRIPT.parents[1] / "skills"
        paths = sorted(source.glob("*/SKILL.md"))
        commands = [
            {"name": f"skill:{p.parent.name}", "source": "skill",
             "sourceInfo": {"path": str(p)}}
            for p in paths
        ]
        # Extension and prompt-template commands are not skills and must be ignored.
        commands.append({"name": "plan", "source": "extension", "sourceInfo": {"path": "x"}})
        for scenario in ("all", "missing", "override", "rpc-error"):
            with self.subTest(scenario=scenario):
                entries = [command.copy() for command in commands]
                reply = {"type": "response", "command": "get_commands", "success": True}
                if scenario == "missing":
                    entries = entries[1:]
                if scenario == "override":
                    entries[0]["sourceInfo"] = {"path": str(self.temp / "SKILL.md")}
                if scenario == "rpc-error":
                    reply.update(success=False, error="boom")
                reply["data"] = {"commands": entries}
                self.fake_pi(json.dumps(reply))
                result = self.run_tool("verify", "--harness", "pi", "--cwd", str(self.temp))
                if scenario == "all":
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn("PASS Pi discovered", result.stdout)
                else:
                    self.assertEqual(result.returncode, 1)
                    self.assertIn("FAIL Pi discovery", result.stderr)
                    if scenario == "rpc-error":
                        self.assertIn("boom", result.stderr)
                    else:
                        self.assertIn(paths[0].parent.name, result.stderr)

    def test_verify_skips_without_pi(self):
        result = self.run_tool("verify", "--harness", "pi")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SKIP Pi discovery", result.stdout)

    def test_pi_exiting_before_it_answers_fails(self):
        fake = self.temp / "pi"
        fake.write_text(f"#!{sys.executable}\nimport sys\nsys.exit(0)\n")
        fake.chmod(0o755)
        result = self.run_tool("verify", "--harness", "pi", "--cwd", str(self.temp))
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL Pi discovery", result.stderr)

    def fake_openclaw(self, listing, infos, fail=()):
        # `fail` names the subcommand ("list" or a skill name) that exits 1 like the real CLI.
        fake = self.temp / "openclaw"
        fake.write_text(
            f"#!{sys.executable}\n"
            "import json, sys\n"
            f"listing, infos, fail = json.loads({json.dumps(listing)!r}), "
            f"json.loads({json.dumps(infos)!r}), {list(fail)!r}\n"
            "args = sys.argv[1:]\n"
            "assert args[:1] == ['skills'] and args[-1] == '--json', args\n"
            "target = 'list' if args[1] == 'list' else args[2]\n"
            "if target in fail:\n"
            "    print(json.dumps({'ok': False}))\n"
            "    print('Skill not found', file=sys.stderr)\n"
            "    sys.exit(1)\n"
            "print(json.dumps(listing if args[1] == 'list' else infos[args[2]]))\n"
        )
        fake.chmod(0o755)

    def test_openclaw_checks_listed_skills_against_the_catalog_paths(self):
        source = SCRIPT.parents[1] / "skills"
        paths = sorted(source.glob("*/SKILL.md"))
        first = paths[0].parent.name
        for scenario in ("all", "missing", "disabled", "ineligible", "override", "list-error",
                         "info-error"):
            with self.subTest(scenario=scenario):
                skills = [{"name": p.parent.name, "eligible": True, "disabled": False}
                          for p in paths]
                # A bundled skill that is not in the catalog must be ignored, not looked up.
                skills.append({"name": "1password", "eligible": True, "disabled": False})
                infos = {p.parent.name: {"filePath": str(p)} for p in paths}
                fail = ()
                if scenario == "missing":
                    skills = skills[1:]
                if scenario == "disabled":
                    skills[0]["disabled"] = True
                if scenario == "ineligible":
                    skills[0]["eligible"] = False
                if scenario == "override":
                    infos[first] = {"filePath": str(self.temp / "SKILL.md")}
                if scenario == "list-error":
                    fail = ("list",)
                if scenario == "info-error":
                    fail = (first,)
                self.fake_openclaw({"skills": skills}, infos, fail)
                result = self.run_tool("verify", "--harness", "openclaw", "--cwd", str(self.temp))
                if scenario == "all":
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn("PASS OpenClaw discovered", result.stdout)
                else:
                    self.assertEqual(result.returncode, 1)
                    self.assertIn("FAIL OpenClaw discovery", result.stderr)
                    if scenario in ("missing", "disabled", "ineligible", "override"):
                        self.assertIn(first, result.stderr)
                    else:
                        self.assertIn("Skill not found", result.stderr)

    def test_verify_skips_without_openclaw(self):
        result = self.run_tool("verify", "--harness", "openclaw")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SKIP OpenClaw discovery", result.stdout)

    def test_openclaw_printing_malformed_json_fails(self):
        fake = self.temp / "openclaw"
        fake.write_text(f"#!{sys.executable}\nprint('not json')\n")
        fake.chmod(0o755)
        result = self.run_tool("verify", "--harness", "openclaw", "--cwd", str(self.temp))
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL OpenClaw discovery", result.stderr)

    def fake_hermes(self, rows, header=True, fail=False, always_cut=False, stray=False):
        # Rows are (name, source, status). Like Rich, the fake cuts every cell with an ellipsis
        # when COLUMNS is narrower than 200, so a caller that does not ask for width gets a
        # truncated table, which `verify` must reject.
        fake = self.temp / "hermes"
        fake.write_text(
            f"#!{sys.executable}\n"
            "import json, os, sys\n"
            f"rows, header, fail = json.loads({json.dumps(rows)!r}), {header!r}, {fail!r}\n"
            f"always_cut, stray = {always_cut!r}, {stray!r}\n"
            "assert sys.argv[1:] == ['skills', 'list'], sys.argv\n"
            "if fail:\n"
            "    print('boom', file=sys.stderr)\n"
            "    sys.exit(1)\n"
            "cut = (lambda v: v[:3] + '\\u2026') if always_cut or int(os.environ.get('COLUMNS', '80')) < 200 else str\n"
            "if header:\n"
            "    print('\\u2503 Name \\u2503 Category \\u2503 Source \\u2503 Trust \\u2503 Status \\u2503')\n"
            "for name, source, status in rows:\n"
            "    cells = [cut(name), '', cut(source), 'local', cut(status)]\n"
            "    print('\\u2502 ' + ' \\u2502 '.join(cells) + ' \\u2502')\n"
            "if stray:\n"
            "    print('\\u2502 a wrapped note line \\u2502')\n"
            "print(len(rows), 'local')\n"
        )
        fake.chmod(0o755)

    def test_hermes_checks_listed_skills_against_the_catalog(self):
        names = sorted(p.parent.name for p in (SCRIPT.parents[1] / "skills").glob("*/SKILL.md"))
        for scenario in ("all", "missing", "disabled", "builtin", "truncated", "no-table",
                         "list-error", "bundled-extra", "stray-line", "hub", "zero-rows", "sources"):
            with self.subTest(scenario=scenario):
                rows = [[name, "external", "enabled"] for name in names]
                # A Hermes builtin that is not in the catalog must be ignored.
                rows.append(["apple-notes", "local", "enabled"])
                header, fail, always_cut = True, False, scenario == "truncated"
                if scenario == "missing":
                    rows = rows[1:]
                if scenario == "disabled":
                    rows[0][2] = "disabled"
                if scenario == "builtin":
                    rows[0][1] = "builtin"
                if scenario == "hub":
                    rows[0][1] = "skills-sh"
                if scenario == "zero-rows":
                    rows = []
                if scenario == "sources":
                    rows[0][1], rows[1][1] = "project", "create_dir"
                if scenario == "no-table":
                    header = False
                if scenario == "list-error":
                    fail = True
                if scenario == "bundled-extra":
                    rows.append([names[0], "builtin", "enabled"])
                self.fake_hermes(rows, header, fail, always_cut, scenario == "stray-line")
                result = self.run_tool("verify", "--harness", "hermes", "--cwd", str(self.temp))
                if scenario in ("all", "bundled-extra", "stray-line", "sources"):
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn("PASS Hermes Agent discovered", result.stdout)
                    continue
                self.assertEqual(result.returncode, 1)
                self.assertIn("FAIL Hermes Agent discovery", result.stderr)
                if scenario in ("missing", "disabled", "builtin", "hub", "zero-rows"):
                    self.assertIn(names[0], result.stderr)
                elif scenario == "truncated":
                    self.assertIn("truncated", result.stderr)
                elif scenario == "no-table":
                    self.assertIn("no skills table", result.stderr)
                elif scenario == "list-error":
                    self.assertIn("boom", result.stderr)

    def test_hermes_asks_for_a_wide_table(self):
        names = sorted(p.parent.name for p in (SCRIPT.parents[1] / "skills").glob("*/SKILL.md"))
        self.fake_hermes([[name, "local", "enabled"] for name in names])
        # The fake cuts cells when COLUMNS is under 200, so an ambient wide COLUMNS must not leak in.
        with unittest.mock.patch.dict(os.environ):
            os.environ.pop("COLUMNS", None)
            result = self.run_tool("verify", "--harness", "hermes", "--cwd", str(self.temp))
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_verify_skips_without_hermes(self):
        result = self.run_tool("verify", "--harness", "hermes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SKIP Hermes Agent discovery", result.stdout)

    def test_export_copies_pinned_assets_and_preserves_existing_destination(self):
        (self.temp / "git").symlink_to(shutil.which("git"))
        args = ("export", "--revision", "HEAD", "--destination", str(self.destination))
        result = self.run_tool(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        commit = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=SCRIPT.parents[1], text=True,
        )
        self.assertEqual((self.destination / "source-revision.txt").read_text(), commit)
        for name in ("skills/repo-health/SKILL.md", "scripts/align-labels.sh",
                     "agents/pr-review-orchestrator.md", "LICENSE"):
            expected = subprocess.check_output(
                ["git", "show", f"HEAD:{name}"], cwd=SCRIPT.parents[1],
            )
            path = self.destination / name
            self.assertTrue(path.is_file())
            self.assertFalse(path.is_symlink())
            self.assertEqual(path.read_bytes(), expected)
        result = self.run_tool(*args)
        self.assertEqual(result.returncode, 1)
        self.assertIn("already exists", result.stderr)

    def test_omp_checks_the_source_used_for_the_bare_skill_name(self):
        result = self.link()
        self.assertEqual(result.returncode, 0, result.stderr)
        skills = [
            {"name": link.name, "filePath": str(link / "SKILL.md"), "hide": False}
            for link in sorted(self.destination.iterdir())
        ]
        fake_omp = self.temp / "omp"
        for shadowed in (False, True):
            with self.subTest(shadowed=shadowed):
                entries = [skill.copy() for skill in skills]
                if shadowed:
                    entries[0]["name"] = f"agents/{skills[0]['name']}"
                    entries.append({
                        **skills[0], "filePath": str(self.temp / "cache" / "SKILL.md"),
                    })
                reply = json.dumps({"skills": entries, "warnings": []})
                fake_omp.write_text(
                    f"#!{sys.executable}\n"
                    "import sys\n"
                    "assert sys.argv[1:] == ['skill', 'list', '--json']\n"
                    f"print({reply!r})\n"
                )
                fake_omp.chmod(0o755)
                result = self.run_tool("verify", "--harness", "omp", "--cwd", str(self.temp))
                self.assertEqual(result.returncode, int(shadowed), result.stderr)
                if shadowed:
                    self.assertIn("cache/SKILL.md", result.stderr)
                else:
                    self.assertIn("PASS OMP discovered", result.stdout)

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

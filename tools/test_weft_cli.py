#!/usr/bin/env python3
"""Unit tests for the `bin/weft` CLI fixes."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT_DIR = Path(__file__).resolve().parent.parent
WEFT_CLI_PATH = ROOT_DIR / "bin" / "weft"


def load_weft_module():
    loader = importlib.machinery.SourceFileLoader("weft_cli", str(WEFT_CLI_PATH))
    spec = importlib.util.spec_from_loader("weft_cli", loader)
    assert spec is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["weft_cli"] = mod
    loader.exec_module(mod)
    return mod


weft = load_weft_module()


class WeftCliTests(unittest.TestCase):
    def test_validate_weft_version_blocks_traversal_and_toml_injection(self) -> None:
        self.assertEqual(weft.validate_weft_version("0.35.0"), "0.35.0")
        self.assertEqual(weft.validate_weft_version(" 1.2.3-rc.1 "), "1.2.3-rc.1")
        for bad in (
            "../../outside",
            '1.0" }\n[x]\na="',
            "0.35.0/extra",
            "0.35.0\\extra",
            "",
            "latest",
            "0.29..0",
        ):
            with self.assertRaises(ValueError, msg=f"Expected rejection for {bad!r}"):
                weft.validate_weft_version(bad)

        # End-to-end CLI rejects malicious --weft-version with exit code 2
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp) / "demo"
            rc = weft.main(
                [
                    "new",
                    "demo",
                    "--dir",
                    str(out_dir),
                    "--weft-version",
                    "../../outside",
                    "--no-interactive",
                ]
            )
            self.assertEqual(rc, 2)
            self.assertFalse(out_dir.exists())

    def test_missing_local_weft_does_not_leave_half_created_dir(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_local = Path(tmp) / "missing-weft"
            fake_local.mkdir()
            out_dir = Path(tmp) / "myapp"
            rc = weft.main(
                [
                    "new",
                    "myapp",
                    "--dir",
                    str(out_dir),
                    "--local-weft",
                    str(fake_local),
                    "--no-interactive",
                ]
            )
            self.assertEqual(rc, 1)
            self.assertFalse(out_dir.exists())

    def test_print_spec_summary_fails_on_missing_empty_corrupt_or_unrun(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = Path(tmp)
            # 1. Missing build/behaviors
            self.assertFalse(weft.print_spec_summary(proj))

            beh_dir = proj / "build" / "behaviors"
            beh_dir.mkdir(parents=True)
            # 2. Empty directory
            self.assertFalse(weft.print_spec_summary(proj))

            # 3. Corrupt JSON file
            bad_json = beh_dir / "bad.json"
            bad_json.write_text("{not valid json", encoding="utf-8")
            self.assertFalse(weft.print_spec_summary(proj))
            bad_json.unlink()

            # 4. Unrun behavior record (neither pureRan nor realRan) must NOT pass
            unrun = {
                "id": "unrun",
                "area": "Auth",
                "persona": "Guest",
                "title": "Never ran",
                "pureRan": False,
                "purePassed": False,
                "realRan": False,
                "realPassed": False,
                "steps": [],
            }
            (beh_dir / "unrun.json").write_text(json.dumps(unrun), encoding="utf-8")
            self.assertFalse(weft.print_spec_summary(proj))

            # 5. Valid passing record passes
            passing = dict(unrun, pureRan=True, purePassed=True)
            (beh_dir / "unrun.json").write_text(json.dumps(passing), encoding="utf-8")
            self.assertTrue(weft.print_spec_summary(proj))

    def test_generated_readme_uses_behaviors_not_stale_spec_report(self) -> None:
        spec = weft.ProjectSpec(
            name="demo",
            title="Demo",
            arch="minimal",
            db="none",
            ui="api",
            weft_version="0.35.0",
            flix_version="0.82.3",
        )
        files = weft.build_project_files(spec)
        readme = files["README.md"]
        self.assertIn("/_behaviors", readme)
        self.assertIn("build/behaviors/*.json", readme)
        self.assertNotIn("spec-report.html", readme)
        self.assertNotIn("/_specs", readme)

    def test_dev_port_zero_sets_port_env_var(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = Path(tmp)
            (proj / "flix.toml").write_text('[package]\nname = "demo"\n', encoding="utf-8")
            captured_env = {}

            def fake_run(cmd, cwd=None, env=None):
                captured_env.update(env or {})
                return subprocess.CompletedProcess(cmd, 0)

            with mock.patch.object(weft.subprocess, "run", side_effect=fake_run):
                rc = weft.main(["dev", "--dir", str(proj), "--port", "0", "--once", "--no-test"])
            self.assertEqual(rc, 0)
            self.assertEqual(captured_env.get("PORT"), "0")

    def test_migrate_status_lint_and_make(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = Path(tmp)
            src = proj / "src"
            src.mkdir()
            (src / "Schema.flix").write_text(
                'Migration.make(1, "init_users", "CREATE TABLE users (id INTEGER PRIMARY KEY);")\n'
                'Migration.makeReversible(2, "add_email", "ALTER TABLE users ADD COLUMN email TEXT;", "ALTER TABLE users DROP COLUMN email;")\n',
                encoding="utf-8",
            )
            self.assertEqual(weft.main(["migrate", "status", "--dir", str(proj)]), 0)
            self.assertEqual(weft.main(["migrate", "lint", "--dir", str(proj), "--strict"]), 0)

            out_file = proj / "mig3.flix"
            rc_safe = weft.main(
                [
                    "migrate",
                    "make",
                    "add_tier",
                    "--dir",
                    str(proj),
                    "--up-sql",
                    "ALTER TABLE users ADD COLUMN tier TEXT NOT NULL DEFAULT 'free';",
                    "--down-sql",
                    "ALTER TABLE users DROP COLUMN tier;",
                    "--output",
                    str(out_file),
                    "--strict",
                ]
            )
            self.assertEqual(rc_safe, 0)
            content = out_file.read_text(encoding="utf-8")
            self.assertIn("Migration.makeReversible(", content)
            self.assertIn("3,", content)
            self.assertIn("all operations SAFE", content)

            rc_unsafe = weft.main(
                [
                    "migrate",
                    "make",
                    "drop_users",
                    "--dir",
                    str(proj),
                    "--up-sql",
                    "DROP TABLE users;",
                    "--strict",
                ]
            )
            self.assertEqual(rc_unsafe, 1)


if __name__ == "__main__":
    unittest.main()

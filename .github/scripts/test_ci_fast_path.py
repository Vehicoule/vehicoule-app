#!/usr/bin/env python3
"""Deterministic unit & git-fixture tests for .github/scripts/ci_fast_path.py."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

import ci_fast_path as fp  # noqa: E402


def _git(repo: Path, *args: str) -> str:
    res = subprocess.run(
        ["git", "-C", str(repo), *args],
        capture_output=True,
        text=True,
        check=True,
    )
    return res.stdout.strip()


def _init_fixture_repo(root: Path) -> str:
    _git(root, "init", "-b", "main")
    _git(root, "config", "user.email", "ci-test@vehicoule.invalid")
    _git(root, "config", "user.name", "CI Test")

    (root / "README.md").write_text("# Vehicoule\n\nSee [Plan](docs/PLAN.md).\n", encoding="utf-8")
    (root / "docs").mkdir()
    (root / "docs" / "PLAN.md").write_text("# Plan\n", encoding="utf-8")
    (root / "crates" / "core").mkdir(parents=True)
    (root / "crates" / "core" / "lib.rs").write_text("pub fn ok() {}\n", encoding="utf-8")
    skill = root / ".agents" / "skills" / "demo-skill"
    (skill / "references").mkdir(parents=True)
    (skill / "SKILL.md").write_text(
        "---\nname: demo-skill\ndescription: Demo skill.\n---\nSee [ref](references/guide.md).\n",
        encoding="utf-8",
    )
    (skill / "references" / "guide.md").write_text("# Guide\n", encoding="utf-8")

    _git(root, "add", ".")
    _git(root, "commit", "-m", "base")
    return _git(root, "rev-parse", "HEAD")


def _full_pass_results() -> dict[str, str]:
    return {
        "classify": "success",
        "docs-check": "success",
        "lint-and-security": "success",
        "rust-workspace": "success",
        "cross-platform": "success",
        "android": "success",
        "weekly-mutation-test": "skipped",
    }


def _docs_pass_results() -> dict[str, str]:
    return {
        "classify": "success",
        "docs-check": "success",
        "lint-and-security": "skipped",
        "rust-workspace": "skipped",
        "cross-platform": "skipped",
        "android": "skipped",
        "weekly-mutation-test": "skipped",
    }


class ClassifyTests(unittest.TestCase):
    def test_compose_pr_with_docs_then_renamed_rust_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            base = _init_fixture_repo(repo)
            ui = repo / "apps/android/app/src/main/java/org/vehicoule"
            ui.mkdir(parents=True)
            (ui / "AndroidShell.kt").write_text("class AndroidShell")
            (repo / "docs/PLAN.md").write_text("# Updated")
            _git(repo, "add", ".")
            _git(repo, "commit", "-m", "update UI and docs")
            head = _git(repo, "rev-parse", "HEAD")
            self.assertEqual(fp.classify_git_pr("pull_request", base, head, repo)[0], "ui")
            _git(repo, "mv", "crates/core/lib.rs", str(ui / "MiniPlayer.kt"))
            _git(repo, "commit", "-m", "move Rust source")
            head = _git(repo, "rev-parse", "HEAD")
            self.assertEqual(fp.classify_git_pr("pull_request", base, head, repo)[0], "full")

    def test_flutter_ui_fast_path(self) -> None:
        paths = ["apps/flutter/lib/main.dart", "apps/flutter/test/player/widget_test.dart"]
        for path in paths:
            self.assertEqual(fp.classify_paths([path])[0], "ui")
        self.assertEqual(fp.classify_paths(paths + ["README.md"])[0], "ui")
        self.assertEqual(fp.classify_paths(paths + ["crates/core/lib.rs"])[0], "full")

    def test_ui_allowlist_and_mixed_changes(self) -> None:
        paths = [
            "apps/android/app/src/main/res/drawable/ic_play.xml",
            "apps/android/app/src/main/res/values-fr/strings.xml",
            "apps/desktop/src/main/kotlin/org/vehicoule/desktop/Main.kt",
            "apps/shared/src/commonMain/composeResources/values/strings.xml",
            "apps/shared/src/commonMain/kotlin/org/vehicoule/shared/player/PlaybackUi.kt",
            "apps/shared/src/commonTest/kotlin/org/vehicoule/shared/theme/ThemeTest.kt",
        ]
        self.assertEqual(fp.classify_paths(paths)[0], "ui")
        for path in (
            "apps/android/app/src/main/java/org/vehicoule/MainActivity.kt",
            "apps/android/app/src/main/java/org/vehicoule/Unknown.kt",
            "apps/android/playback/src/main/java/org/vehicoule/ffi/vehicoule_ffi.kt",
            "apps/android/playback/src/main/java/org/vehicoule/playback/Media3PlayerBridge.kt",
            "apps/android/app/src/main/java/org/vehicoule/../Unknown.kt",
            "apps/android/app/src/main/AndroidManifest.xml",
            "apps/android/build-rust-ffi.sh",
            "apps/shared/src/hostMain/kotlin/org/vehicoule/shared/player/FfiPlaybackUi.kt",
            "apps/shared/build.gradle.kts",
            "apps/flutter/pubspec.yaml",
            "apps/flutter/pubspec.lock",
            "apps/flutter/android/app/build.gradle.kts",
            "apps/flutter/lib/../main.dart",
            "apps/flutter/lib/generated.g.dart",
            "apps/flutter/tool/build.dart",
            ".github/workflows/ci.yml",
            "Cargo.lock",
            "VEHICOULE_PLUGINS_REV",
        ):
            self.assertEqual(fp.classify_paths([*paths, path])[0], "full", path)

    def test_docs_only_pr_takes_fast_path(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            base = _init_fixture_repo(repo)
            _git(repo, "checkout", "-b", "pr/docs-only")
            (repo / "docs" / "PLAN.md").write_text("# Plan\n\nUpdated.\n", encoding="utf-8")
            (repo / "docs" / "licenses").mkdir()
            (repo / "docs" / "licenses" / "foo.txt").write_text("MIT\n", encoding="utf-8")
            (repo / "docs" / "licenses" / "foo.json").write_text('{"ok": true}\n', encoding="utf-8")
            (repo / ".agents" / "skills" / "demo-skill" / "references" / "guide.md").write_text(
                "# Guide v2\n", encoding="utf-8"
            )
            _git(repo, "add", ".")
            _git(repo, "commit", "-m", "docs update")
            head = _git(repo, "rev-parse", "HEAD")

            mode, _ = fp.classify_git_pr("pull_request", base, head, repo)
            self.assertEqual(mode, "docs")

    def test_mixed_docs_and_code_pr_runs_full_ci(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            base = _init_fixture_repo(repo)
            _git(repo, "checkout", "-b", "pr/mixed")
            (repo / "docs" / "PLAN.md").write_text("# Plan v2\n", encoding="utf-8")
            (repo / "crates" / "core" / "lib.rs").write_text("pub fn ok() -> u8 { 1 }\n", encoding="utf-8")
            _git(repo, "add", ".")
            _git(repo, "commit", "-m", "mixed update")
            head = _git(repo, "rev-parse", "HEAD")

            mode, reason = fp.classify_git_pr("pull_request", base, head, repo)
            self.assertEqual(mode, "full")
            self.assertIn("crates/core/lib.rs", reason)

    def test_renamed_from_code_to_docs_runs_full_ci(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            base = _init_fixture_repo(repo)
            _git(repo, "checkout", "-b", "pr/rename-code")
            _git(repo, "mv", "crates/core/lib.rs", "docs/renamed.md")
            _git(repo, "commit", "-m", "rename code to docs")
            head = _git(repo, "rev-parse", "HEAD")

            mode, reason = fp.classify_git_pr("pull_request", base, head, repo)
            self.assertEqual(mode, "full")
            self.assertIn("crates/core/lib.rs", reason)

    def test_renamed_from_docs_to_code_runs_full_ci(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            base = _init_fixture_repo(repo)
            _git(repo, "checkout", "-b", "pr/rename-docs-to-code")
            _git(repo, "mv", "docs/PLAN.md", "crates/core/moved.rs")
            _git(repo, "commit", "-m", "rename docs to code")
            head = _git(repo, "rev-parse", "HEAD")

            mode, reason = fp.classify_git_pr("pull_request", base, head, repo)
            self.assertEqual(mode, "full")
            self.assertIn("crates/core/moved.rs", reason)

    def test_deleted_code_file_runs_full_ci(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            base = _init_fixture_repo(repo)
            _git(repo, "checkout", "-b", "pr/delete-code")
            _git(repo, "rm", "crates/core/lib.rs")
            _git(repo, "commit", "-m", "delete code")
            head = _git(repo, "rev-parse", "HEAD")

            mode, _ = fp.classify_git_pr("pull_request", base, head, repo)
            self.assertEqual(mode, "full")

    def test_symlink_in_docs_fails_closed_to_full_ci(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            base = _init_fixture_repo(repo)
            _git(repo, "checkout", "-b", "pr/symlink")
            os.symlink("PLAN.md", repo / "docs" / "link.md")
            _git(repo, "add", "docs/link.md")
            _git(repo, "commit", "-m", "add symlink")
            head = _git(repo, "rev-parse", "HEAD")

            mode, reason = fp.classify_git_pr("pull_request", base, head, repo)
            self.assertEqual(mode, "full")
            self.assertIn("120000", reason)

    def test_unrecognized_or_script_files_in_docs_or_skills_run_full_ci(self) -> None:
        for bad_path in (
            ".github/workflows/ci.yml",
            ".github/scripts/ci_fast_path.py",
            "docs/helper.sh",
            "docs/tool.py",
            ".agents/licenses/nsh.txt",
            ".agents/skills/demo-skill/scripts/run.sh",
            ".agents/skills/demo-skill/extra.py",
            ".agents/.DS_Store",
            "Cargo.toml",
            "Cargo.lock",
            "VEHICOULE_PLUGINS_REV",
            "../escape.md",
            "docs/../crates/core/lib.rs",
        ):
            self.assertFalse(fp.is_allowlisted_docs_path(bad_path), f"should reject {bad_path}")

    def test_unavailable_or_ambiguous_diff_fails_closed_to_full(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            base = _init_fixture_repo(repo)

            mode, _ = fp.classify_git_pr("pull_request", base, base, repo)
            self.assertEqual(mode, "full")

            mode, _ = fp.classify_git_pr("pull_request", "", base, repo)
            self.assertEqual(mode, "full")

            mode, _ = fp.classify_git_pr("pull_request", base, "0" * 40, repo)
            self.assertEqual(mode, "full")

            for ev in ("push", "workflow_dispatch", "schedule"):
                mode, _ = fp.classify_git_pr(ev, base, base, repo)
                self.assertEqual(mode, "full")


class SkillMetadataTests(unittest.TestCase):
    def test_valid_skill_metadata_and_non_execution(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            _init_fixture_repo(repo)
            sentinel = repo / "should_not_exist"
            (repo / ".agents" / "skills" / "demo-skill" / "SKILL.md").write_text(
                f"---\nname: demo-skill\ndescription: \"$(touch {sentinel})\"\n---\n```bash\ntouch {sentinel}\n```\n",
                encoding="utf-8",
            )
            agents_dir = repo / ".agents" / "skills" / "demo-skill" / "agents"
            agents_dir.mkdir()
            (agents_dir / "openai.yaml").write_text(
                "interface:\n  display_name: |\n    Demo\n  short_description: Short\n  default_prompt: Prompt\n",
                encoding="utf-8",
            )
            self.assertEqual(fp.check_skills_and_metadata(repo), [])
            self.assertFalse(sentinel.exists())

    def test_invalid_frontmatter_openai_yaml_and_license_json_fail(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            _init_fixture_repo(repo)
            (repo / ".agents" / "skills" / "demo-skill" / "SKILL.md").write_text(
                "---\nname: wrong-name\ndescription: x\n---\n", encoding="utf-8"
            )
            agents_dir = repo / ".agents" / "skills" / "demo-skill" / "agents"
            agents_dir.mkdir()
            (agents_dir / "openai.yaml").write_text(
                "interface:\n  display_name: Demo\n", encoding="utf-8"
            )
            lic_dir = repo / "docs" / "licenses"
            lic_dir.mkdir()
            (lic_dir / "broken.json").write_text("{invalid json", encoding="utf-8")

            errs = fp.check_skills_and_metadata(repo)
            self.assertTrue(any("wrong-name" in e for e in errs), errs)
            self.assertTrue(any("short_description" in e for e in errs), errs)
            self.assertTrue(any("invalid JSON" in e for e in errs), errs)


class GateTests(unittest.TestCase):
    def test_ui_pr_allows_skips_only_for_rust_platform_and_mutation_jobs(self) -> None:
        results = _full_pass_results()
        results["rust-workspace"] = results["cross-platform"] = "skipped"
        ok, failures = fp.evaluate_ci_gate("pull_request", "ui", results)
        self.assertTrue(ok, failures)
        for event in ("push", "workflow_dispatch", "schedule"):
            self.assertFalse(fp.evaluate_ci_gate(event, "ui", results)[0])
        for job, expected in results.items():
            for status in ("failure", "cancelled", "", "skipped"):
                if status == expected:
                    continue
                invalid = {**results, job: status}
                ok, _ = fp.evaluate_ci_gate("pull_request", "ui", invalid)
                self.assertFalse(ok, f"expected gate failure when {job}={status}")
        self.assertFalse(fp.evaluate_ci_gate("pull_request", "unknown", _full_pass_results())[0])

    def test_docs_route_passes_when_docs_check_succeeds_and_heavy_skipped(self) -> None:
        ok, failures = fp.evaluate_ci_gate("pull_request", "docs", _docs_pass_results())
        self.assertTrue(ok, failures)

    def test_docs_route_propagates_docs_check_failure(self) -> None:
        results = _docs_pass_results()
        results["docs-check"] = "failure"
        ok, failures = fp.evaluate_ci_gate("pull_request", "docs", results)
        self.assertFalse(ok)
        self.assertTrue(any("docs-check" in f for f in failures), failures)

    def test_docs_route_forbidden_on_push_main(self) -> None:
        ok, _ = fp.evaluate_ci_gate("push", "docs", _docs_pass_results())
        self.assertFalse(ok)

    def test_full_route_passes_when_all_required_jobs_succeed(self) -> None:
        ok, failures = fp.evaluate_ci_gate("pull_request", "full", _full_pass_results())
        self.assertTrue(ok, failures)

    def test_full_route_propagates_any_job_failure_or_unexpected_skip(self) -> None:
        for job in (
            "classify",
            "docs-check",
            "lint-and-security",
            "rust-workspace",
            "cross-platform",
            "android",
        ):
            for bad_status in ("failure", "cancelled", "skipped"):
                results = _full_pass_results()
                results[job] = bad_status
                ok, _ = fp.evaluate_ci_gate("pull_request", "full", results)
                self.assertFalse(ok, f"expected gate failure when {job}={bad_status}")

    def test_schedule_requires_mutation_test_success(self) -> None:
        results = _full_pass_results()
        results["weekly-mutation-test"] = "failure"
        ok, _ = fp.evaluate_ci_gate("schedule", "full", results)
        self.assertFalse(ok)


if __name__ == "__main__":
    unittest.main()

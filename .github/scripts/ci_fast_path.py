#!/usr/bin/env python3
"""Conservative docs/skills and UI CI fast-path classifier, skill metadata checker, and final CI gate.

- `classify` and `gate` use Python stdlib only.
- `check-skills` uses `yaml.safe_load` (PyYAML, preinstalled on `ubuntu-latest`) and `json.loads`
  — no custom YAML/Markdown parsers, and never executes vendored skill instructions.
- Local Markdown link verification is delegated to `lychee --offline` in CI.
"""

from __future__ import annotations

import argparse
from collections.abc import Iterable, Mapping
import json
import os
from pathlib import Path
import re
import subprocess
import sys

HEX_SHA_RE = re.compile(r"^[0-9a-fA-F]{40}$")
SKILL_NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
SAFE_SEGMENT_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
ROOT_DOCS_ALLOWLIST = frozenset({"README.md", "AGENTS.md"})
ALLOWED_FILE_MODES = frozenset({"000000", "100644"})
# Only Compose and Flutter sources and resources covered by the Android + desktop job.
# Host adapters, generated bindings, manifests and build inputs stay on full CI.
UI_PATH_RE = re.compile(
    r"apps/(?:"
    r"android/app/src/main/java/org/vehicoule/(?:AndroidShell|MiniPlayer)\.kt"
    r"|android/app/src/main/res/(?:drawable|values|values-fr|values-night)/[a-z0-9_]+\.xml"
    r"|flutter/(?:lib|test)/(?:[a-z0-9_]+/)*[a-z0-9_]+\.dart"
    r"|desktop/src/main/kotlin/org/vehicoule/desktop/Main\.kt"
    r"|shared/src/common(?:Main|Test)/kotlin/org/vehicoule/shared/(?:player|theme)/[A-Za-z0-9_]+\.kt"
    r"|shared/src/commonMain/composeResources/values(?:-fr)?/[a-z0-9_]+\.xml"
    r")"
)
REQUIRED_FULL_JOBS = (
    "lint-and-security",
    "rust-workspace",
    "cross-platform",
    "android",
)
ALL_GATE_JOBS = (
    "classify",
    "docs-check",
    *REQUIRED_FULL_JOBS,
    "weekly-mutation-test",
)


def is_allowlisted_docs_path(raw_path: str) -> bool:
    """Return True only for narrowly allowlisted, inert docs and skill resource paths."""
    if not raw_path or raw_path.startswith("/") or raw_path.endswith("/") or "\\" in raw_path:
        return False
    if any(ord(ch) < 32 for ch in raw_path):
        return False

    parts = raw_path.split("/")
    if any(p in ("", ".", "..") for p in parts):
        return False

    if len(parts) == 1:
        return parts[0] in ROOT_DOCS_ALLOWLIST

    if parts[0] == "docs":
        if len(parts) == 3 and parts[1] == "licenses":
            name = parts[2]
            return bool(SAFE_SEGMENT_RE.match(name)) and (
                name.endswith(".txt") or name.endswith(".json")
            )
        return all(SAFE_SEGMENT_RE.match(p) for p in parts[1:]) and parts[-1].endswith(".md")

    if len(parts) >= 4 and parts[0] == ".agents" and parts[1] == "skills":
        if not SKILL_NAME_RE.match(parts[2]):
            return False
        rest = parts[3:]
        if rest in (["SKILL.md"], ["LICENSE.txt"], ["agents", "openai.yaml"]):
            return True
        if len(rest) >= 2 and rest[0] == "references":
            return all(SAFE_SEGMENT_RE.match(p) for p in rest[1:]) and rest[-1].endswith(".md")
        return False

    return False


def classify_paths(paths: Iterable[str]) -> tuple[str, str]:
    """Only allowlisted PR paths can skip Rust workspace and platform checks."""
    path_list = list(paths)
    if not path_list:
        return "full", "empty diff (fail-closed)"

    non_docs = [p for p in path_list if not is_allowlisted_docs_path(p)]
    for path in non_docs:
        if not UI_PATH_RE.fullmatch(path):
            return "full", f"path outside docs and UI allowlists: {path!r}"
    if non_docs:
        return "ui", f"all {len(non_docs)} non-docs file(s) match UI allowlist"
    return "docs", f"all {len(path_list)} changed file(s) match inert docs/skills allowlist"


def _parse_raw_z_diff(raw_stdout: bytes) -> tuple[list[str] | None, str | None]:
    """Parse `git diff --no-renames --raw -z` output, rejecting symlinks/executables/submodules."""
    tokens = raw_stdout.split(b"\x00")
    if tokens and tokens[-1] == b"":
        tokens.pop()
    if not tokens:
        return [], None
    if len(tokens) % 2 != 0:
        return None, "malformed git diff --raw -z record count (fail-closed)"

    paths: list[str] = []
    for idx in range(0, len(tokens), 2):
        try:
            meta = tokens[idx].decode("utf-8")
            path = tokens[idx + 1].decode("utf-8")
        except UnicodeDecodeError:
            return None, "non-UTF-8 path in diff (fail-closed)"

        fields = meta.lstrip(":").split()
        if len(fields) < 5:
            return None, f"malformed git diff --raw metadata for {path} (fail-closed)"
        old_mode, new_mode = fields[0], fields[1]
        if old_mode not in ALLOWED_FILE_MODES or new_mode not in ALLOWED_FILE_MODES:
            return (
                None,
                f"non-regular file mode ({old_mode}->{new_mode}) on {path} (fail-closed)",
            )
        paths.append(path)
    return paths, None


def classify_git_pr(
    event_name: str,
    base_sha: str,
    head_sha: str,
    repo_root: Path,
) -> tuple[str, str]:
    """Classify a GitHub event + PR diff conservatively; fail closed to 'full' on any ambiguity."""
    if event_name != "pull_request":
        return "full", f"event '{event_name}' always runs full CI"

    if not HEX_SHA_RE.match(base_sha) or not HEX_SHA_RE.match(head_sha):
        return "full", "missing or invalid PR base/head SHA (fail-closed)"

    try:
        for label, sha in (("base", base_sha), ("head", head_sha)):
            res = subprocess.run(
                ["git", "-C", str(repo_root), "cat-file", "-e", f"{sha}^{{commit}}"],
                capture_output=True,
                text=True,
                check=False,
            )
            if res.returncode != 0:
                return "full", f"{label} commit {sha[:12]} unavailable locally (fail-closed)"

        mb = subprocess.run(
            ["git", "-C", str(repo_root), "merge-base", base_sha, head_sha],
            capture_output=True,
            text=True,
            check=False,
        )
        merge_base = mb.stdout.strip()
        if mb.returncode != 0 or not HEX_SHA_RE.match(merge_base):
            return "full", "could not determine merge-base between PR base and head (fail-closed)"

        # `--no-renames --raw -z` emits both old and new paths on any rename and exposes git file
        # modes so symlinks (120000), executables (100755), and submodules (160000) fail closed.
        diff = subprocess.run(
            [
                "git",
                "-C",
                str(repo_root),
                "diff",
                "--no-renames",
                "--raw",
                "-z",
                merge_base,
                head_sha,
            ],
            capture_output=True,
            check=False,
        )
        if diff.returncode != 0:
            return "full", f"git diff failed with exit {diff.returncode} (fail-closed)"

        decoded_paths, parse_err = _parse_raw_z_diff(diff.stdout)
        if parse_err is not None or decoded_paths is None:
            return "full", parse_err or "diff parse error (fail-closed)"
    except OSError as exc:
        return "full", f"git invocation failed: {exc} (fail-closed)"

    return classify_paths(decoded_paths)


def check_skills_and_metadata(repo_root: Path) -> list[str]:
    """Verify SKILL.md YAML frontmatter, openai.yaml metadata, and license JSON via PyYAML/json."""
    import yaml  # Standard `python3-yaml` on Ubuntu runners; loaded lazily so classify/gate stay stdlib-only.

    errors: list[str] = []

    skills_dir = repo_root / ".agents" / "skills"
    if skills_dir.is_dir():
        for skill_dir in sorted(skills_dir.iterdir()):
            if skill_dir.name.startswith(".") or not (skill_dir.is_dir() or skill_dir.is_symlink()):
                continue
            rel_dir = skill_dir.relative_to(repo_root)
            if skill_dir.is_symlink():
                errors.append(f"{rel_dir}: symlinks are not allowed")
                continue
            if not SKILL_NAME_RE.match(skill_dir.name):
                errors.append(f"{rel_dir}: invalid skill directory name")

            skill_md = skill_dir / "SKILL.md"
            if skill_md.is_symlink() or not skill_md.is_file():
                errors.append(f"{rel_dir}: missing regular SKILL.md")
                continue

            try:
                lines = skill_md.read_text(encoding="utf-8").splitlines()
            except (OSError, UnicodeDecodeError) as exc:
                errors.append(f"{skill_md.relative_to(repo_root)}: unreadable UTF-8: {exc}")
                continue

            if not lines or lines[0] != "---" or "---" not in lines[1:]:
                errors.append(f"{skill_md.relative_to(repo_root)}: missing '---' YAML frontmatter")
            else:
                end_idx = lines.index("---", 1)
                try:
                    fm = yaml.safe_load("\n".join(lines[1:end_idx]))
                except yaml.YAMLError as exc:
                    errors.append(f"{skill_md.relative_to(repo_root)}: invalid YAML frontmatter: {exc}")
                    fm = None
                if not isinstance(fm, dict):
                    errors.append(f"{skill_md.relative_to(repo_root)}: frontmatter must be a YAML mapping")
                else:
                    if fm.get("name") != skill_dir.name:
                        errors.append(
                            f"{skill_md.relative_to(repo_root)}: frontmatter name {fm.get('name')!r} != {skill_dir.name!r}"
                        )
                    if not isinstance(fm.get("description"), str) or not fm["description"].strip():
                        errors.append(f"{skill_md.relative_to(repo_root)}: frontmatter missing non-empty 'description'")

            openai_yaml = skill_dir / "agents" / "openai.yaml"
            if openai_yaml.exists() or openai_yaml.is_symlink():
                rel_oy = openai_yaml.relative_to(repo_root)
                if openai_yaml.is_symlink():
                    errors.append(f"{rel_oy}: symlinks are not allowed")
                else:
                    try:
                        data = yaml.safe_load(openai_yaml.read_text(encoding="utf-8"))
                    except (OSError, UnicodeDecodeError, yaml.YAMLError) as exc:
                        errors.append(f"{rel_oy}: invalid YAML: {exc}")
                        data = None
                    iface = data.get("interface") if isinstance(data, dict) else None
                    if not isinstance(iface, dict):
                        errors.append(f"{rel_oy}: missing 'interface' mapping")
                    else:
                        for req in ("display_name", "short_description", "default_prompt"):
                            if not isinstance(iface.get(req), str) or not iface[req].strip():
                                errors.append(f"{rel_oy}: missing or empty interface.{req}")

    licenses_dir = repo_root / "docs" / "licenses"
    if licenses_dir.is_dir():
        for json_file in sorted(licenses_dir.glob("*.json")):
            rel_j = json_file.relative_to(repo_root)
            if json_file.is_symlink():
                errors.append(f"{rel_j}: symlinks are not allowed")
                continue
            try:
                json.loads(json_file.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
                errors.append(f"{rel_j}: invalid JSON: {exc}")

    return errors


def evaluate_ci_gate(
    event_name: str,
    classify_mode: str,
    job_results: Mapping[str, str],
) -> tuple[bool, list[str]]:
    """Evaluate final CI gate status; fails closed on any failure, cancellation, or unexpected skip."""
    failures: list[str] = []
    allowed_skips: set[str] = set()
    if event_name not in ("schedule", "workflow_dispatch"):
        allowed_skips.add("weekly-mutation-test")

    if classify_mode in ("docs", "ui"):
        if event_name != "pull_request":
            failures.append(f"{classify_mode} fast path is forbidden for event '{event_name}'")
        if classify_mode == "docs":
            allowed_skips.update(REQUIRED_FULL_JOBS)
        else:
            allowed_skips.update(("rust-workspace", "cross-platform"))
    elif classify_mode != "full":
        failures.append(f"unrecognized classify mode '{classify_mode}'")

    for name in ALL_GATE_JOBS:
        status = job_results.get(name, "")
        if status == "skipped" and name in allowed_skips:
            continue
        if status != "success":
            failures.append(f"job '{name}' did not succeed in {classify_mode} mode (status={status})")

    return (len(failures) == 0), failures


def _write_github_output(output_path: str, values: Mapping[str, str]) -> None:
    with open(output_path, "a", encoding="utf-8") as fh:
        for k, v in values.items():
            clean_v = v.replace("\r", " ").replace("\n", " ")
            fh.write(f"{k}={clean_v}\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Vehicoule CI fast-path helper")
    sub = parser.add_subparsers(dest="command", required=True)

    p_cls = sub.add_parser("classify", help="Classify PR diff as docs, ui or full")
    p_cls.add_argument("--event-name", default=os.environ.get("GITHUB_EVENT_NAME", ""))
    p_cls.add_argument("--base-sha", default=os.environ.get("PR_BASE_SHA", ""))
    p_cls.add_argument("--head-sha", default=os.environ.get("PR_HEAD_SHA", ""))
    p_cls.add_argument("--repo-root", default=".")
    p_cls.add_argument("--github-output", default=os.environ.get("GITHUB_OUTPUT", ""))

    p_skills = sub.add_parser("check-skills", help="Verify skill YAML metadata and license JSON")
    p_skills.add_argument("--repo-root", default=".")

    p_gate = sub.add_parser("gate", help="Evaluate final CI status across all jobs")
    p_gate.add_argument("--event-name", default=os.environ.get("GITHUB_EVENT_NAME", ""))
    p_gate.add_argument("--classify-mode", default=os.environ.get("CLASSIFY_MODE", ""))
    p_gate.add_argument("--classify-result", default=os.environ.get("RESULT_CLASSIFY", ""))
    p_gate.add_argument("--docs-check-result", default=os.environ.get("RESULT_DOCS_CHECK", ""))
    p_gate.add_argument("--lint-result", default=os.environ.get("RESULT_LINT", ""))
    p_gate.add_argument("--rust-result", default=os.environ.get("RESULT_RUST", ""))
    p_gate.add_argument("--cross-platform-result", default=os.environ.get("RESULT_CROSS_PLATFORM", ""))
    p_gate.add_argument("--android-result", default=os.environ.get("RESULT_ANDROID", ""))
    p_gate.add_argument("--mutation-result", default=os.environ.get("RESULT_MUTATION", ""))

    args = parser.parse_args(argv)

    if args.command == "classify":
        mode, reason = classify_git_pr(
            event_name=args.event_name,
            base_sha=args.base_sha,
            head_sha=args.head_sha,
            repo_root=Path(args.repo_root),
        )
        print(f"[ci-classify] mode={mode} ({reason})")
        if args.github_output:
            _write_github_output(args.github_output, {"mode": mode, "reason": reason})
        return 0

    if args.command == "check-skills":
        errors = check_skills_and_metadata(Path(args.repo_root))
        if errors:
            for err in errors:
                print(f"[skills-check] ERROR: {err}", file=sys.stderr)
            print(f"[skills-check] FAILED with {len(errors)} error(s)", file=sys.stderr)
            return 1
        print("[skills-check] OK: skill frontmatter/metadata and license JSON verified")
        return 0

    if args.command == "gate":
        job_results = {
            "classify": args.classify_result,
            "docs-check": args.docs_check_result,
            "lint-and-security": args.lint_result,
            "rust-workspace": args.rust_result,
            "cross-platform": args.cross_platform_result,
            "android": args.android_result,
            "weekly-mutation-test": args.mutation_result,
        }
        ok, failures = evaluate_ci_gate(
            event_name=args.event_name,
            classify_mode=args.classify_mode,
            job_results=job_results,
        )
        summary = " ".join(f"{k}={v}" for k, v in job_results.items())
        print(f"[ci-gate] event={args.event_name} mode={args.classify_mode} {summary}")
        if not ok:
            for msg in failures:
                print(f"[ci-gate] FAIL: {msg}", file=sys.stderr)
            return 1
        print("[ci-gate] PASS")
        return 0

    return 2


if __name__ == "__main__":
    raise SystemExit(main())

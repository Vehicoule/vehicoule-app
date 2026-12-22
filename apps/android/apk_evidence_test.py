"""Offline provenance tests. No Android SDK, network, device or actual APK required."""

import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import warnings
import zipfile

import apk_evidence as evidence


# ELF64 little-endian ET_DYN / AArch64 prefix. The real APK check also validates
# the UniFFI exports from the pre-strip library, not from this stub.
RAW = b"\x7fELF\x02\x01" + bytes(10) + b"\x03\x00\xb7\x00" + b"raw"
STRIPPED = RAW[:-3] + b"stripped"


class EvidenceTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.repo = root / "repo"
        self.plugins = root / "vehicoule-plugins"
        self.jni = root / "rust/jniLibs"
        self.library = self.jni / evidence.LIBRARY
        self.library.parent.mkdir(parents=True)
        self.library.write_bytes(RAW)
        self.apk = root / "app-debug.apk"
        self.assets = root / "assets"
        self.assets.mkdir()
        (self.assets / "track.mp3").write_bytes(b"fixture")
        (self.assets / "track.jpg").write_bytes(b"art")

        for folder in (self.plugins, self.repo):
            folder.mkdir()
            self.git(folder, "init", "-q")
            (folder / "main.rs").write_text("fn main() {}\n")
            if folder == self.repo:
                for path in evidence.LOCKS:
                    (folder / path).parent.mkdir(exist_ok=True, parents=True)
                    (folder / path).write_text("locked")
                (folder / "VEHICOULE_PLUGINS_REV").write_text(
                    self.git(self.plugins, "rev-parse", "HEAD")
                )
            self.git(folder, "add", ".")
            self.git(folder, "commit", "-qm", "base")
        self.before = evidence.source_info(self.repo)
        self.native = evidence.native_record(self.jni, self.before)

    @staticmethod
    def git(repo, *args):
        return subprocess.check_output(
            ["git", "-C", repo, "-c", "user.name=Tester", "-c", "user.email=t@example.org",
             "-c", "commit.gpgSign=false", *args], text=True,
        ).strip()

    def test_requires_matching_source_lock_and_library_even_in_dirty_tree(self):
        with self.assertRaises(FileNotFoundError):
            evidence.check_prebuilt(self.jni, self.before)
        evidence.receipt(self.jni).write_text(json.dumps(self.native))
        self.assertEqual(evidence.check_prebuilt(self.jni, self.before), self.native)
        self.library.write_bytes(STRIPPED)
        with self.assertRaisesRegex(ValueError, "stale"):
            evidence.check_prebuilt(self.jni, self.before)
        self.library.write_bytes(RAW)
        (self.repo / "main.rs").write_text("a tracked change")
        dirty = evidence.source_info(self.repo)
        self.assertTrue(dirty["dirty"])
        with self.assertRaisesRegex(ValueError, "stale"):
            evidence.check_prebuilt(self.jni, dirty)
        evidence.receipt(self.jni).write_text(json.dumps(evidence.native_record(self.jni, dirty)))
        (self.repo / "main.rs").write_text("a different change")
        with self.assertRaisesRegex(ValueError, "stale"):
            evidence.check_prebuilt(self.jni, evidence.source_info(self.repo))
        (self.repo / "Cargo.lock").write_text("updated")
        self.assertNotEqual(dirty["locks"], evidence.source_info(self.repo)["locks"])

    def test_tracks_untracked_content_and_rejects_dirty_sibling(self):
        new = self.repo / "new.rs"
        new.write_text("first")
        first = evidence.source_info(self.repo)
        self.assertTrue(first["dirty"])
        new.write_text("second")
        self.assertNotEqual(first["diff_sha256"], evidence.source_info(self.repo)["diff_sha256"])
        (self.plugins / "main.rs").write_text("edited")
        with self.assertRaisesRegex(ValueError, "pinned"):
            evidence.source_info(self.repo)

    def test_build_rejects_mid_build_changes_wrong_abi_and_empty_output(self):
        with self.assertRaisesRegex(ValueError, "during"):
            evidence.record_build(self.jni, self.before, {**self.before, "sha": "0" * 40})
        self.assertFalse(evidence.receipt(self.jni).exists())
        for data in (b"", RAW.replace(b"\xb7", b"\x3e"), b"not an ELF"):
            self.library.write_bytes(data)
            with self.assertRaisesRegex(ValueError, "AArch64"):
                evidence.native_record(self.jni, self.before)

    def archive(self, libraries, *, fixtures=True, extra=None):
        with zipfile.ZipFile(self.apk, "w") as archive, warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            for path, data in libraries:
                archive.writestr(path, data)
            if fixtures:
                for asset in self.assets.iterdir():
                    archive.write(asset, "assets/" + asset.name)
            if extra:
                archive.writestr(*extra)

    @staticmethod
    def badge(variant):
        package = {"compose-debug": "org.vehicoule",
                   "benchmark-profile": "org.vehicoule.flutter.scrolltest"}.get(
                       variant, "org.vehicoule.flutter")
        lines = [
            f"package: name='{package}' versionCode='1'",
            "native-code: 'arm64-v8a'",
            "uses-permission: name='android.permission.INTERNET'",
        ]
        if variant != "flutter-release":
            lines.append("application-debuggable")
        return "\n".join(lines)

    @staticmethod
    def payload(variant):
        if variant == "compose-debug":
            return set()
        return {"lib/arm64-v8a/libflutter.so", "assets/flutter_assets/kernel_blob.bin"
                if variant == "flutter-debug" else "lib/arm64-v8a/libapp.so"}

    def inspect(self, variant="flutter-debug", *, badge=None):
        with (
            patch.object(evidence, "badging", return_value=self.badge(variant) if badge is None else badge),
            patch.object(evidence, "check_variant", return_value={}),
        ):
            return evidence.inspect_apk(self.apk, variant, self.library, self.native, self.assets)

    def test_application_mode_and_payload_cannot_be_swapped(self):
        for variant in (*evidence.VARIANTS, "benchmark-profile"):
            package = self.badge(variant)
            entries = self.payload(variant)
            evidence.check_variant(variant, package, entries)
            for other in (*evidence.VARIANTS, "benchmark-profile"):
                if variant == other:
                    continue
                with self.subTest(expected=variant, actual=other):
                    with self.assertRaisesRegex(ValueError, "variant"):
                        evidence.check_variant(variant, self.badge(other), self.payload(other))
        with self.assertRaisesRegex(ValueError, "variant"):
            evidence.check_variant("flutter-debug", self.badge("flutter-debug"), set())

    def test_receipt_is_bound_to_the_actual_apk_and_invalidated_before_a_failed_check(self):
        self.archive([(evidence.ENTRY, RAW)])
        with patch.object(evidence, "verify_bindings"):
            report = self.inspect()
        record = evidence.receipt(self.apk)
        evidence.save_record(record, report)
        self.assertEqual(evidence.read_apk(self.apk, "flutter-debug", self.before), report)
        evidence.save_record(record, {**report, "identity": {}})
        with self.assertRaisesRegex(ValueError, "stale"):
            evidence.read_apk(self.apk, "flutter-debug", self.before)
        evidence.save_record(record, report)
        with self.assertRaises(ValueError):
            evidence.read_apk(self.apk, "flutter-profile", self.before)
        self.apk.write_bytes(b"replaced")
        with self.assertRaisesRegex(ValueError, "stale"):
            evidence.read_apk(self.apk, "flutter-debug", self.before)
        with patch.object(evidence, "source_info", return_value=self.before), self.assertRaises(FileNotFoundError):
            evidence.check_apk("flutter-debug", self.apk, self.jni)
        self.assertFalse(record.exists())

    def test_atomic_apk_replacement_during_binding_check_is_not_attested(self):
        self.archive([(evidence.ENTRY, RAW)])
        with (
            patch.object(evidence, "verify_bindings",
                         side_effect=lambda _: self.apk.write_bytes(b"replacement")),
            self.assertRaisesRegex(ValueError, "changed"),
        ):
            self.inspect()

    def test_bindings_and_exact_strip_use_the_same_unstripped_input(self):
        self.archive([(evidence.ENTRY, STRIPPED)])
        observed = []
        with (
            patch.object(evidence, "stripped_bytes", return_value=STRIPPED) as strip,
            patch.object(evidence, "verify_bindings", side_effect=lambda data: observed.append(data)),
        ):
            report = self.inspect()
        strip.assert_called_once_with(RAW)
        self.assertEqual(observed, [RAW])
        self.assertEqual(report["bindings_input_sha256"], self.native["library_sha256"])
        self.assertEqual(report["native"], self.native)
        self.assertEqual(report["apk_sha256"], hashlib.sha256(self.apk.read_bytes()).hexdigest())
        self.assertEqual(report["packaged_sha256"], hashlib.sha256(STRIPPED).hexdigest())
        self.assertIn("strip-unneeded", report["packaging"])
        self.assertEqual(report["fixture_count"], 2)

    def test_identity_allowed_but_missing_or_different_library_fails_before_bindgen(self):
        with (
            patch.object(evidence, "stripped_bytes", return_value=STRIPPED),
            patch.object(evidence, "verify_bindings") as bindgen,
        ):
            self.archive([(evidence.ENTRY, RAW)])
            self.assertEqual(self.inspect()["packaging"], "identity")
            for libs in (
                [], [(evidence.ENTRY, RAW + b"broken")],
                [(evidence.ENTRY, RAW)] * 2,
                [(evidence.ENTRY, RAW), (evidence.ENTRY.replace("arm64-v8a", "x86"), RAW)],
            ):
                self.archive(libs)
                with self.assertRaises(ValueError):
                    self.inspect()
            bindgen.assert_called_once_with(RAW)

    def test_unrelated_native_dependencies_may_not_add_abis(self):
        for variant in (*evidence.VARIANTS, "benchmark-profile"):
            fixtures = variant in ("flutter-debug", "benchmark-profile")
            for abi in ("armeabi-v7a", "x86_64"):
                with self.subTest(variant=variant, abi=abi), patch.object(evidence, "verify_bindings") as bindgen:
                    self.archive([(evidence.ENTRY, RAW), (f"lib/{abi}/libjnidispatch.so", b"unrelated")],
                                 fixtures=fixtures)
                    with self.assertRaisesRegex(ValueError, "ZIP ABIs"):
                        self.inspect(variant)
                    bindgen.assert_not_called()

    def test_badging_must_independently_advertise_only_arm64(self):
        self.archive([(evidence.ENTRY, RAW), ("lib/arm64-v8a/libjnidispatch.so", b"runtime")])
        badge = self.badge("flutter-debug")
        with patch.object(evidence, "verify_bindings") as bindgen:
            for advertised in ("", "native-code: 'x86_64'", "native-code: 'arm64-v8a' 'x86_64'"):
                with self.subTest(advertised=advertised), self.assertRaisesRegex(ValueError, "badging"):
                    self.inspect(badge=badge.replace("native-code: 'arm64-v8a'", advertised))
            bindgen.assert_not_called()
            self.assertEqual(self.inspect()["identity"]["native_abis"], [evidence.ABI])

    def test_debug_and_benchmark_need_exact_fixtures_regular_profile_and_release_must_exclude(self):
        with patch.object(evidence, "verify_bindings"):
            self.archive([(evidence.ENTRY, RAW)], fixtures=False)
            for variant in ("flutter-debug", "benchmark-profile"):
                with self.assertRaisesRegex(ValueError, "fixture"):
                    self.inspect(variant)
            for variant in ("flutter-profile", "flutter-release", "compose-debug"):
                self.assertEqual(self.inspect(variant)["fixture_count"], 0)
            for extra in (("assets/track.jpg", b"art"), ("assets/other.mp3", b"leaked")):
                self.archive([(evidence.ENTRY, RAW)], fixtures=False, extra=extra)
                for variant in ("flutter-profile", "flutter-release"):
                    with self.assertRaisesRegex(ValueError, "fixture"):
                        self.inspect(variant)
            self.archive([(evidence.ENTRY, RAW)])
            self.assertEqual(self.inspect("benchmark-profile")["fixture_count"], 2)
            (self.assets / "track.mp3").write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "fixture"):
                self.inspect()

    def test_hidden_os_metadata_files_in_debug_assets_are_ignored(self):
        self.archive([(evidence.ENTRY, RAW)])
        (self.assets / ".DS_Store").write_bytes(b"finder metadata")
        nested = self.assets / "nested"
        nested.mkdir()
        (nested / ".DS_Store").write_bytes(b"nested finder metadata")
        hidden_dir = self.assets / ".Spotlight-V100"
        hidden_dir.mkdir()
        (hidden_dir / "VolumeConfiguration.plist").write_bytes(b"plist")
        with patch.object(evidence, "verify_bindings"):
            self.assertEqual(self.inspect("flutter-debug")["fixture_count"], 2)
            self.assertEqual(self.inspect("benchmark-profile")["fixture_count"], 2)
            self.archive([(evidence.ENTRY, RAW)], fixtures=False)
            self.assertEqual(self.inspect("flutter-release")["fixture_count"], 0)
            hidden_fixture_dir = self.assets / ".preview"
            hidden_fixture_dir.mkdir()
            (hidden_fixture_dir / "cover.jpg").write_bytes(b"secret cover")
            self.archive(
                [(evidence.ENTRY, RAW)],
                fixtures=False,
                extra=("assets/.preview/cover.jpg", b"secret cover"),
            )
            for variant in ("flutter-profile", "flutter-release"):
                with self.assertRaisesRegex(ValueError, "fixture"):
                    self.inspect(variant)
            only_hidden = self.assets.parent / "only-hidden"
            only_hidden.mkdir()
            (only_hidden / ".DS_Store").write_bytes(b"finder metadata")
            with zipfile.ZipFile(self.apk) as archive, self.assertRaisesRegex(ValueError, "Missing debug fixture"):
                evidence.check_fixtures(archive, "flutter-debug", only_hidden)


    def test_aot_libapp_so_symbol_scan_passes_clean_and_rejects_contaminated(self):
        clean_libapp = b"\x7fELF\x02\x01" + bytes(10) + b"\x03\x00\xb7\x00" + b"clean_aot_code"
        dirty_libapp = clean_libapp + b"LocalDebugExploreSource" + b"_editorialOrder"

        # Non-release/benchmark variants skip the scan, even with debug-explore markers.
        for variant in ("flutter-debug", "benchmark-profile"):
            with self.subTest(variant=variant, case="allowed"):
                self.archive([(evidence.ENTRY, RAW), ("lib/arm64-v8a/libapp.so", dirty_libapp)])
                with patch.object(evidence, "verify_bindings"):
                    report = self.inspect(variant)
                self.assertEqual(report["aot_debug_explore_symbols"], [])

        # Clean AOT variants: libapp.so without forbidden markers passes.
        for variant in ("flutter-profile", "flutter-release"):
            with self.subTest(variant=variant, case="clean"):
                self.archive(
                    [(evidence.ENTRY, RAW), ("lib/arm64-v8a/libapp.so", clean_libapp)],
                    fixtures=False,
                )
                with patch.object(evidence, "verify_bindings"):
                    report = self.inspect(variant)
                self.assertEqual(report["aot_debug_explore_symbols"], [])

        # Contaminated AOT variants: code symbols fail in both profile and release.
        for marker in (b"LocalDebugExploreSource", b"_editorialOrder"):
            for variant in ("flutter-profile", "flutter-release"):
                with self.subTest(variant=variant, marker=marker):
                    self.archive(
                        [(evidence.ENTRY, RAW),
                         ("lib/arm64-v8a/libapp.so", clean_libapp + marker)],
                        fixtures=False,
                    )
                    with (
                        patch.object(evidence, "verify_bindings"),
                        self.assertRaisesRegex(ValueError, "debug-explore"),
                    ):
                        self.inspect(variant)

        # Profile snapshots retain part-file script URIs for the VM service even when
        # all code symbols are tree-shaken; release must still exclude the URI string.
        self.archive(
            [(evidence.ENTRY, RAW),
             ("lib/arm64-v8a/libapp.so", clean_libapp + b"debug_catalog.dart")],
            fixtures=False,
        )
        with patch.object(evidence, "verify_bindings"):
            self.assertEqual(self.inspect("flutter-profile")["aot_debug_explore_symbols"], [])
        with (
            patch.object(evidence, "verify_bindings"),
            self.assertRaisesRegex(ValueError, "debug_catalog.dart"),
        ):
            self.inspect("flutter-release")

        # Multiple forbidden markers are all reported.
        self.archive(
            [(evidence.ENTRY, RAW), ("lib/arm64-v8a/libapp.so", dirty_libapp)],
            fixtures=False,
        )
        with (
            patch.object(evidence, "verify_bindings"),
            self.assertRaisesRegex(ValueError, "LocalDebugExploreSource"),
        ):
            self.inspect("flutter-release")

if __name__ == "__main__":
    unittest.main()

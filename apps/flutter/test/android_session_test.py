"""Offline checks for the Android session probe, without an attached device."""

import os
import unittest
from unittest.mock import patch
from xml.etree import ElementTree as ET

import android_session as session


class SessionTest(unittest.TestCase):
    def test_requires_an_explicit_debug_target(self):
        with patch.dict(os.environ, {}, clear=True), patch.object(session, "shell") as shell:
            with self.assertRaises(RuntimeError):
                session.main()
            shell.assert_not_called()
            os.environ["ANDROID_SERIAL"] = "test"
            shell.return_value = "flags=[ HAS_CODE ]"
            with self.assertRaises(RuntimeError):
                session.main()
            shell.assert_called_once_with("dumpsys", "package", session.PACKAGE)

    @staticmethod
    def media(title="Sillage", artist="Lina Mora", state="PAUSED",
              active="true", package=session.PACKAGE, position=12345):
        return f"""
        package={package}
        active={active}
        state=PlaybackState {{state={state}(2), position={position}, buffered position=5000}}
        metadata:size=4, description={title}, {artist}, null
        """

    def test_only_one_explicitly_active_target_with_a_unique_fixture_counts(self):
        dump = (self.media(package=session.PACKAGE + ".scrolltest", position=500)
                + self.media(active="false", position=700) + self.media())
        self.assertEqual(session.media_sample(dump, "PAUSED"), ("vehicoule-sillage", 12345))
        self.assertIsNone(session.media_sample(dump, "PLAYING"))
        for bad in (
            self.media().replace("active=true", ""),
            self.media().replace("active=true", "inactive=true"),
            self.media(active="false"), self.media(artist="Unknown"),
            self.media() + self.media(state="PLAYING"),
            self.media() + self.media(), self.media().replace("description=", ""),
            self.media().replace("Sillage", "Sillage II"),
            self.media().replace("metadata:", "package=unrelated\nmetadata:"),
        ):
            with self.subTest(dump=bad):
                self.assertIsNone(session.media_sample(bad, "PAUSED"))

    def test_identical_position_on_another_fixture_is_not_a_resume(self):
        with patch.object(session, "shell", return_value=self.media("Outside In", "Milo Jane")):
            with self.assertRaisesRegex(AssertionError, "vehicoule-outside"):
                session.position("PAUSED", track_id="vehicoule-sillage")

    def test_system_pause_requires_media_button_routing_to_the_target(self):
        routed = f"Media button session is {session.PACKAGE}/MediaSession (userId=0)"
        playing = self.media(state="PLAYING")
        self.assertIsNotNone(session.media_sample(routed + playing, "PLAYING", need_button=True))
        for bad in ("", routed.replace("flutter/", "flutter.scrolltest/"), routed + "\n" + routed):
            self.assertIsNone(session.media_sample(bad + playing, "PLAYING", need_button=True))

    def test_restored_selection_must_be_in_the_mini_player_not_the_feed(self):
        controls = [
            ET.Element("node", {"content-desc": "Ouvrir le lecteur", "enabled": "true",
                                "bounds": "[20,300][270,380]"}),
            ET.Element("node", {"content-desc": "Outside In\nMilo Jane",
                                "bounds": "[20,250][250,280]"}),
            ET.Element("node", {"content-desc": "Sillage", "bounds": "[80,305][240,330]"}),
            ET.Element("node", {"text": "Lina Mora", "bounds": "[80,335][250,362]"}),
        ]
        with patch.object(session, "nodes", return_value=controls):
            self.assertEqual(session.mini_fixture(), "vehicoule-sillage")
            controls[1].set("bounds", "[20,310][250,330]")
            self.assertIsNone(session.mini_fixture())
            controls.pop(1)
            controls[-1].set("text", "Milo Jane")
            self.assertIsNone(session.mini_fixture())

    def test_input_requires_the_exact_resumed_activity(self):
        ours = "topResumedActivity=ActivityRecord{hash u0 org.vehicoule.flutter/.MainActivity t42}"
        other = ours.replace("flutter/", "flutter.scrolltest/")
        with patch.object(session, "shell") as shell:
            for bad in ("", other, ours + "\n" + other, ours.replace("Main", "Other")):
                shell.return_value = bad
                with self.assertRaises(RuntimeError):
                    session.tap("[1,1][3,3]")
            self.assertFalse(any(c.args[0] == "input" for c in shell.call_args_list))
            shell.return_value = ours
            session.tap("[1,1][3,3]")
            shell.assert_called_with("input", "tap", "2", "2")

    def test_apk_hash_is_checked_before_launch_and_split_installs_are_rejected(self):
        digest = "a" * 64
        path = "/data/app/~~AAA/org.vehicoule.flutter-BBB==/base.apk"
        with (
            patch.object(session.evidence, "read_apk", return_value={"apk_sha256": digest}),
            patch.object(session.evidence, "source_info"),
            patch.object(session, "shell") as shell,
        ):
            shell.side_effect = [f"package:{path}", digest + "  " + path]
            self.assertEqual(session.installed_debug(), digest)
            for answers in ([f"package:{path}", "b" * 64 + "  " + path],
                            [f"package:{path}\npackage:{path}"], ["package:/untrusted;path/base.apk"]):
                shell.side_effect = answers
                with self.assertRaises(RuntimeError):
                    session.installed_debug()

    def test_orderly_checkpoint_and_no_fence_trial_are_distinct(self):
        with patch.object(session, "suspend") as suspend, patch.object(session, "shell") as shell:
            session.stop_for_restore(abrupt=True)
            suspend.assert_not_called()
            shell.assert_called_once_with("am", "force-stop", session.PACKAGE)
            session.stop_for_restore(abrupt=False)
            suspend.assert_called_once_with()

    def test_checkpoint_requires_a_positive_pid_scoped_commit_marker(self):
        with (
            patch.object(session, "shell", side_effect=["42", "1234.5"]),
            patch.object(session, "send_input"),
            patch.object(session, "in_background", return_value=True),
            patch.object(session.subprocess, "run"),
            patch.object(session.subprocess, "check_output", return_value="") as logcat,
        ):
            with self.assertRaisesRegex(RuntimeError, "checkpoint"):
                session.suspend()
            self.assertEqual(logcat.call_args.args[0][2:6], ["--pid", "42", "-T", "1234.5"])

    def test_wrong_restored_fixture_fails_before_changing_its_favorite(self):
        track = "vehicoule-sillage"
        with (
            patch.dict(os.environ, {"ANDROID_SERIAL": "isolated"}),
            patch.object(session, "shell", return_value="flags=[ DEBUGGABLE ]") as shell,
            patch.object(session, "installed_debug", return_value="local-hash"),
            patch.object(session, "launch"),
            patch.object(session, "tap"),
            patch.object(session, "send_input"),
            patch.object(session, "in_background", return_value=True),
            patch.object(session, "position", side_effect=[
                (track, 50), (track, 500), (track, 750), (track, 33750),
            ]) as position,
            patch.object(session, "button", return_value=("bounds", False)) as button,
            patch.object(session, "timeline", return_value=((10, 350, 50), 0, 45)),
            patch.object(session, "check_stamp"),
            patch.object(session, "suspend"),
            patch.object(session, "mini_fixture", side_effect=[track, "vehicoule-outside"]),
            patch("builtins.print"),
        ):
            with self.assertRaisesRegex(AssertionError, "vehicoule-outside"):
                session.main()
            self.assertTrue(all(call.kwargs["track_id"] == track for call in position.call_args_list[1:]))
            self.assertEqual(button.call_count, 7)
            shell.assert_called_with("am", "force-stop", session.PACKAGE)

    def test_restored_player_requires_enabled_slider_and_correct_elapsed_time(self):
        controls = [
            ET.Element("node", {"class": "android.widget.SeekBar", "enabled": "true",
                                "bounds": "[146,100][194,148]"}),
            ET.Element("node", {"content-desc": "3:00", "bounds": "[330,150][380,174]"}),
            ET.Element("node", {"text": "1:15", "bounds": "[20,150][70,174]"}),
        ]
        with patch.object(session, "nodes", return_value=controls):
            self.assertEqual(session.timeline()[0], (20, 380, 124))
            session.check_stamp(75500)
            with self.assertRaises(AssertionError):
                session.check_stamp(1000)
            controls[0].set("enabled", "false")
            self.assertIsNone(session.timeline())

    def test_background_matches_package_not_prefix(self):
        with patch.object(session, "shell") as shell:
            shell.return_value = "topResumedActivity=ActivityRecord{ org.vehicoule.flutter/.MainActivity}"
            self.assertIsNone(session.in_background())
            shell.return_value = shell.return_value.replace("flutter/", "flutter.scrolltest/")
            self.assertTrue(session.in_background())


if __name__ == "__main__":
    unittest.main()

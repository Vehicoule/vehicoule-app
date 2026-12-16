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

    def test_only_the_active_application_session_counts(self):
        dump = """
        package=org.vehicoule.flutter.scrolltest active=true state=PAUSED(2), position=500
        package=org.vehicoule.flutter active=false state=PAUSED(2), position=700
        package=org.vehicoule.flutter active=true state=PAUSED(2), position=12345
        """
        self.assertEqual(session.media_position(dump, "PAUSED"), 12345)
        self.assertIsNone(session.media_position(dump, "PLAYING"))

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

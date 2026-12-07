import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import version


class VersionToolTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.pubspec = self.root / "pubspec.yaml"
        self.pubspec.write_text("name: sample\nversion: 1.0.0+1\n", encoding="utf-8")

    def tearDown(self) -> None:
        self.temp.cleanup()

    def test_patch_minor_major_bumps_increment_build_and_reset_lower_parts(self):
        self.assertEqual(str(version.bump_version("patch", self.pubspec)), "1.0.1+2")
        self.assertEqual(str(version.bump_version("minor", self.pubspec)), "1.1.0+3")
        self.assertEqual(str(version.bump_version("major", self.pubspec)), "2.0.0+4")

    def test_set_changes_app_version_and_preserves_build(self):
        self.assertEqual(str(version.set_version("1.2.3", self.pubspec)), "1.2.3+1")
        with self.assertRaisesRegex(ValueError, "X.Y.Z"):
            version.set_version("1.2", self.pubspec)

    def test_release_banner_has_backend_instructions(self):
        self.assertEqual(
            version.release_banner("mac", version.Version(1, 2, 3, 4)),
            '==== RELEASE BUILT: mac  version 1.2.3 (build 4) -> set app_version '
            '"1.2.3" for platform "mac" AND "window" in the backend ====\n'
            "Commit and push pubspec.yaml so the Windows build uses the same version.",
        )

    def test_release_metadata_verifies_app_and_hashes_artifact(self):
        app = self.root / "WorkInsight Tracker.app"
        contents = app / "Contents"
        contents.mkdir(parents=True)
        import plistlib

        with (contents / "Info.plist").open("wb") as target:
            plistlib.dump(
                {
                    "CFBundleShortVersionString": "1.0.0",
                    "CFBundleVersion": "1",
                },
                target,
            )
        artifact = self.root / "app.dmg"
        artifact.write_bytes(b"release")
        dist = self.root / "dist"
        output = version.record_release(
            "mac", artifact, app_path=app, dist_dir=dist, pubspec_path=self.pubspec
        )
        data = json.loads((dist / "release-info.json").read_text(encoding="utf-8"))
        self.assertIn("RELEASE BUILT: mac", output)
        self.assertEqual(data["file_name"], "app.dmg")
        self.assertEqual(data["sha256"], "a4d451ec23463726f72c43d64c710968f6b602cd653b4de8adee1b556240a829")
        self.assertEqual(data["version"], "1.0.0")
        self.assertTrue(data["timestamp"])

    def test_windows_stale_release_check(self):
        release_info = self.root / "release-info.json"
        release_info.write_text(
            json.dumps({"platform": "window", "version": "1.0.0", "build": 1}),
            encoding="utf-8",
        )
        with self.assertRaisesRegex(ValueError, "Pull the latest"):
            version.check_windows_version(
                pubspec_path=self.pubspec, release_info_path=release_info
            )

    def test_banner_output_command(self):
        with patch.object(version, "PUBSPEC_PATH", self.pubspec):
            self.assertEqual(version.main(["show"]), 0)


if __name__ == "__main__":
    unittest.main()

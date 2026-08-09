from __future__ import annotations

import tempfile
import unittest
import zipfile
from pathlib import Path
from sys import path as sys_path
from unittest.mock import patch


sys_path.insert(0, str(Path(__file__).resolve().parents[1]))

from check_apple_archive import (  # noqa: E402
    ArchiveError,
    check_archive_team,
    check_distribution,
    locate_exported_ipa,
    validate_ipa_container,
)


class ExportedIPATests(unittest.TestCase):
    def test_accepts_expected_archive_team_metadata(self) -> None:
        check_archive_team("ABCDE12345", expected_team_id="ABCDE12345")

    def test_accepts_valid_unconfigured_archive_team_metadata(self) -> None:
        check_archive_team("ZYXWV98765", expected_team_id=None)

    def test_rejects_unexpected_archive_team_metadata(self) -> None:
        with self.assertRaisesRegex(ArchiveError, "archive Team ID is wrong"):
            check_archive_team("ZYXWV98765", expected_team_id="ABCDE12345")

    def test_rejects_missing_archive_team_metadata(self) -> None:
        with self.assertRaisesRegex(ArchiveError, "archive Team ID is wrong"):
            check_archive_team(None, expected_team_id="ABCDE12345")

    @patch("check_apple_archive.check_exported_distribution")
    @patch("check_apple_archive.check_archive_structure")
    def test_distribution_gate_checks_archive_and_app_store_export(
        self,
        check_archive_structure,
        check_exported_distribution,
    ) -> None:
        archive = Path("/tmp/SlopLink.xcarchive")
        export = Path("/tmp/appstoreexport")

        check_distribution(archive, export)

        check_archive_structure.assert_called_once_with(archive)
        check_exported_distribution.assert_called_once_with(export)

    def test_locates_exactly_one_ipa_in_app_store_export_directory(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            export = Path(temporary)
            expected = export / "SlopLink.ipa"
            expected.touch()

            self.assertEqual(locate_exported_ipa(export), expected)

    def test_rejects_ambiguous_app_store_export_directory(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            export = Path(temporary)
            (export / "SlopLink.ipa").touch()
            (export / "Other.ipa").touch()

            with self.assertRaisesRegex(ArchiveError, "exactly one IPA"):
                locate_exported_ipa(export)

    def test_accepts_safe_ipa_container(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            ipa = Path(temporary) / "SlopLink.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                archive.writestr("Payload/SlopLink.app/Info.plist", b"plist")

            validate_ipa_container(ipa)

    def test_rejects_ipa_path_traversal(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            ipa = Path(temporary) / "SlopLink.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                archive.writestr("../outside", b"unsafe")

            with self.assertRaisesRegex(ArchiveError, "unsafe path"):
                validate_ipa_container(ipa)


if __name__ == "__main__":
    unittest.main()

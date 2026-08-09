#!/usr/bin/env python3
"""Validate SlopLink's archive structure and exported TestFlight signature."""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any


EXPECTED_TEAM_ID = os.environ.get("SLOPLINK_DEVELOPMENT_TEAM") or None
APP_BUNDLE_ID = os.environ.get("SLOPLINK_BUNDLE_ID", "app.sloplink")
KEYCHAIN_GROUP = os.environ.get(
    "SLOPLINK_KEYCHAIN_GROUP",
    f"{APP_BUNDLE_ID}.shared",
)
MARKETING_VERSION = "0.1.0"
MAX_IPA_MEMBERS = 20_000
MAX_IPA_UNCOMPRESSED_BYTES = 4 * 1024 * 1024 * 1024


class ArchiveError(Exception):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ArchiveError(message)


def load_plist(path: Path) -> dict[str, Any]:
    try:
        value = plistlib.loads(path.read_bytes())
    except (OSError, plistlib.InvalidFileException) as error:
        raise ArchiveError(f"could not parse {path}: {error}") from error
    if not isinstance(value, dict):
        raise ArchiveError(f"{path} must contain a plist dictionary")
    return value


def signed_entitlements(path: Path) -> dict[str, Any]:
    result = subprocess.run(
        ["codesign", "-d", "--entitlements", ":-", "--xml", str(path)],
        check=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if result.returncode != 0:
        detail = result.stderr.decode("utf-8", errors="replace").strip()
        raise ArchiveError(f"codesign could not read {path}: {detail}")
    try:
        value = plistlib.loads(result.stdout)
    except plistlib.InvalidFileException as error:
        raise ArchiveError(f"codesign returned invalid entitlements for {path}") from error
    if not isinstance(value, dict):
        raise ArchiveError(f"codesign returned non-dictionary entitlements for {path}")
    return value


def verify_signature(path: Path) -> None:
    result = subprocess.run(
        ["codesign", "--verify", "--strict", "--verbose=2", str(path)],
        check=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if result.returncode != 0:
        detail = result.stderr.decode("utf-8", errors="replace").strip()
        raise ArchiveError(f"codesign rejected {path}: {detail}")


def check_compiled_icon(assets: Path) -> None:
    result = subprocess.run(
        ["xcrun", "assetutil", "--info", str(assets)],
        check=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if result.returncode != 0:
        detail = result.stderr.decode("utf-8", errors="replace").strip()
        raise ArchiveError(f"assetutil could not inspect {assets}: {detail}")
    try:
        renditions = json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise ArchiveError("assetutil returned invalid JSON for the app icon") from error
    icon_images = [
        item
        for item in renditions
        if isinstance(item, dict)
        and item.get("AssetType") == "Icon Image"
        and item.get("Name") == "SlopLink"
    ]
    appearance_names = {
        str(item.get("Appearance") or "UIAppearanceAny")
        for item in icon_images
    }
    require(
        {"UIAppearanceAny", "UIAppearanceDark", "ISAppearanceTintable"} <= appearance_names,
        "compiled SlopLink icon must include default, dark, and monochrome/tintable renditions",
    )


def check_identity(
    *,
    component: str,
    bundle_id: str,
    entitlements: dict[str, Any],
    team_id: str,
) -> None:
    require(
        entitlements.get("application-identifier") == f"{team_id}.{bundle_id}",
        f"{component} application-identifier is wrong",
    )
    require(
        entitlements.get("com.apple.developer.team-identifier") == team_id,
        f"{component} Team ID is wrong",
    )
    require(
        entitlements.get("keychain-access-groups") == [f"{team_id}.{KEYCHAIN_GROUP}"],
        f"{component} must contain only the SlopLink shared Keychain group",
    )
    require("aps-environment" not in entitlements, f"{component} unexpectedly requests APNs")
    for unused_key in (
        "com.apple.security.application-groups",
        "com.apple.developer.associated-domains",
        "com.apple.developer.icloud-container-identifiers",
        "com.apple.developer.applesignin",
    ):
        require(unused_key not in entitlements, f"{component} unexpectedly contains {unused_key}")


def check_archive_team(
    team: object,
    expected_team_id: str | None = EXPECTED_TEAM_ID,
) -> None:
    require(
        isinstance(team, str) and len(team) == 10 and team.isalnum(),
        "archive Team ID is wrong",
    )
    if expected_team_id is not None:
        require(team == expected_team_id, "archive Team ID is wrong")


def check_product_structure(
    app: Path,
    *,
    source: str,
    check_icon: bool,
) -> None:
    require(app.is_dir(), f"{source} is missing SlopLink.app")

    app_info = load_plist(app / "Info.plist")
    require(
        app_info.get("CFBundleIdentifier") == APP_BUNDLE_ID,
        f"{source} app bundle ID is wrong",
    )
    require(
        app_info.get("CFBundleDisplayName") == "SlopLink",
        f"{source} app display name is wrong",
    )
    require(
        app_info.get("CFBundleShortVersionString") == MARKETING_VERSION,
        f"{source} app version must be {MARKETING_VERSION}",
    )
    require(
        str(app_info.get("MinimumOSVersion", "")).startswith("27."),
        f"{source} app minimum OS must remain iPadOS 27",
    )
    require("UIBackgroundModes" not in app_info, f"{source} app contains unused background modes")
    ipad_icon = (
        app_info.get("CFBundleIcons~ipad", {})
        .get("CFBundlePrimaryIcon", {})
        .get("CFBundleIconName")
    )
    require(ipad_icon == "SlopLink", f"{source} did not compile the SlopLink iPad icon")
    compiled_assets = app / "Assets.car"
    require(compiled_assets.is_file(), f"{source} is missing compiled SlopLink icon assets")
    if check_icon:
        check_compiled_icon(compiled_assets)
    require((app / "PrivacyInfo.xcprivacy").is_file(), f"{source} is missing PrivacyInfo.xcprivacy")


def check_archive_structure(archive: Path) -> None:
    require(archive.is_dir() and archive.suffix == ".xcarchive", f"archive not found: {archive}")
    archive_info = load_plist(archive / "Info.plist")
    application_properties = archive_info.get("ApplicationProperties")
    require(isinstance(application_properties, dict), "archive is missing ApplicationProperties")
    require(
        application_properties.get("ApplicationPath") == "Applications/SlopLink.app",
        "archive application path must be Applications/SlopLink.app",
    )
    require(
        application_properties.get("CFBundleIdentifier") == APP_BUNDLE_ID,
        "archive application bundle identifier is wrong",
    )
    check_archive_team(application_properties.get("Team"))

    app = archive / "Products/Applications/SlopLink.app"
    check_product_structure(app, source="archive", check_icon=True)


def locate_exported_ipa(export: Path) -> Path:
    if export.is_file():
        require(export.suffix.lower() == ".ipa", f"App Store export is not an IPA: {export}")
        return export
    require(export.is_dir(), f"App Store export not found: {export}")
    candidates = sorted(path for path in export.glob("*.ipa") if path.is_file())
    require(
        len(candidates) == 1,
        f"App Store export must contain exactly one IPA; found {len(candidates)} in {export}",
    )
    return candidates[0]


def validate_ipa_container(ipa: Path) -> None:
    try:
        with zipfile.ZipFile(ipa) as archive:
            members = archive.infolist()
    except (OSError, zipfile.BadZipFile) as error:
        raise ArchiveError(f"could not inspect exported IPA {ipa}: {error}") from error

    require(members, "exported IPA is empty")
    require(
        len(members) <= MAX_IPA_MEMBERS,
        f"exported IPA contains too many entries: {len(members)}",
    )
    total_size = 0
    for member in members:
        path = PurePosixPath(member.filename)
        require(
            not path.is_absolute() and ".." not in path.parts,
            f"exported IPA contains an unsafe path: {member.filename}",
        )
        mode = member.external_attr >> 16
        require(
            not stat.S_ISLNK(mode),
            f"exported IPA contains an unsupported symbolic link: {member.filename}",
        )
        total_size += member.file_size
        require(
            total_size <= MAX_IPA_UNCOMPRESSED_BYTES,
            "exported IPA exceeds the uncompressed size limit",
        )


def check_exported_distribution(export: Path) -> None:
    ipa = locate_exported_ipa(export)
    validate_ipa_container(ipa)
    with tempfile.TemporaryDirectory(prefix="sloplink-app-store-export.") as temporary:
        result = subprocess.run(
            ["ditto", "-x", "-k", str(ipa), temporary],
            check=False,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if result.returncode != 0:
            detail = result.stderr.decode("utf-8", errors="replace").strip()
            raise ArchiveError(f"could not extract exported IPA {ipa}: {detail}")
        payload = Path(temporary) / "Payload"
        apps = sorted(path for path in payload.glob("*.app") if path.is_dir())
        require(
            len(apps) == 1 and apps[0].name == "SlopLink.app",
            "exported IPA must contain exactly Payload/SlopLink.app",
        )
        app = apps[0]
        check_product_structure(
            app,
            source="App Store export",
            check_icon=False,
        )
        verify_signature(app)
        app_entitlements = signed_entitlements(app)
        team_id = app_entitlements.get("com.apple.developer.team-identifier")
        require(
            isinstance(team_id, str) and len(team_id) == 10 and team_id.isalnum(),
            "exported app Team ID is invalid",
        )
        if EXPECTED_TEAM_ID is not None:
            require(team_id == EXPECTED_TEAM_ID, "exported app Team ID is wrong")
        check_identity(
            component="exported app",
            bundle_id=APP_BUNDLE_ID,
            entitlements=app_entitlements,
            team_id=team_id,
        )


def check_distribution(archive: Path, app_store_export: Path) -> None:
    check_archive_structure(archive)
    check_exported_distribution(app_store_export)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "archive",
        nargs="?",
        type=Path,
        default=Path(os.environ["CI_ARCHIVE_PATH"]) if os.environ.get("CI_ARCHIVE_PATH") else None,
        help="structural .xcarchive path (defaults to CI_ARCHIVE_PATH)",
    )
    parser.add_argument(
        "--app-store-export",
        type=Path,
        default=(
            Path(os.environ["CI_APP_STORE_SIGNED_APP_PATH"])
            if os.environ.get("CI_APP_STORE_SIGNED_APP_PATH")
            else None
        ),
        help="directory containing the exported TestFlight IPA (defaults to CI_APP_STORE_SIGNED_APP_PATH)",
    )
    arguments = parser.parse_args()
    if arguments.archive is None:
        parser.error("provide an .xcarchive path or set CI_ARCHIVE_PATH")
    if arguments.app_store_export is None:
        parser.error("provide --app-store-export or set CI_APP_STORE_SIGNED_APP_PATH")
    try:
        check_distribution(
            arguments.archive.resolve(),
            arguments.app_store_export.resolve(),
        )
    except ArchiveError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print("SlopLink archive structure and exported TestFlight signature check passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

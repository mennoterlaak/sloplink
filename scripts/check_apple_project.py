#!/usr/bin/env python3
"""Validate SlopLink's iPad-only Apple metadata and release contract.

Archive signing is validated separately by ``check_apple_archive.py``.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import re
import struct
import sys
from pathlib import Path
from typing import Any


APP_BUNDLE_ID = "app.sloplink"
KEYCHAIN_GROUP = f"{APP_BUNDLE_ID}.shared"
STORAGE_NAMESPACE = APP_BUNDLE_ID
MARKETING_VERSION = "0.1.0"
ICON_FILL = "extended-srgb:0.04314,0.07059,0.12549,1.00000"
MERMAID_RESOURCE_NAME = "mermaid.tiny-11.16.0.js"
MERMAID_RESOURCE_SHA256 = (
    "a1bc2282b3d935693780f77931382c517e72eb72ff3427752cbb29941de11bee"
)
MERMAID_LICENSE_NAME = "Mermaid-LICENSE.txt"
MERMAID_FORBIDDEN_CDN = "cdn.jsdelivr.net"
PRIVACY_COLLECTED_DATA_TYPES = {
    "NSPrivacyCollectedDataTypeBrowsingHistory",
    "NSPrivacyCollectedDataTypeDeviceID",
    "NSPrivacyCollectedDataTypeOtherDataTypes",
    "NSPrivacyCollectedDataTypeOtherUserContent",
    "NSPrivacyCollectedDataTypePhotosorVideos",
    "NSPrivacyCollectedDataTypeProductInteraction",
    "NSPrivacyCollectedDataTypeSearchHistory",
}
PRIVACY_APP_FUNCTIONALITY_PURPOSE = [
    "NSPrivacyCollectedDataTypePurposeAppFunctionality"
]


class ProjectError(Exception):
    pass


def load_plist(path: Path) -> dict[str, Any]:
    try:
        value = plistlib.loads(path.read_bytes())
    except (OSError, plistlib.InvalidFileException) as error:
        raise ProjectError(f"could not parse {path}: {error}") from error
    if not isinstance(value, dict):
        raise ProjectError(f"{path} must contain a plist dictionary")
    return value


def load_json(path: Path) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ProjectError(f"could not parse {path}: {error}") from error
    if not isinstance(value, dict):
        raise ProjectError(f"{path} must contain a JSON object")
    return value


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ProjectError(message)


def png_size(path: Path) -> tuple[int, int] | None:
    try:
        header = path.read_bytes()[:24]
    except OSError:
        return None
    if len(header) < 24 or header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR":
        return None
    return struct.unpack(">II", header[16:24])


def check_no_retired_release_identity(repo_root: Path) -> None:
    forbidden = (
        "SlopLinkBootstrapBaseURL",
        "SlopLinkHostReleaseURL",
        "SlopLinkHostReleaseSHA256",
        "SLOPLINK_BOOTSTRAP_BASE_URL",
        "SLOPLINK_HOST_RELEASE_URL",
        "SLOPLINK_HOST_RELEASE_SHA256",
    )
    ignored_parts = {".git", ".build", "artifacts"}
    violations: list[str] = []
    for path in repo_root.rglob("*"):
        relative_path = path.relative_to(repo_root)
        if (
            not path.is_file()
            or relative_path == Path("scripts/check_apple_project.py")
            or any(part in ignored_parts or part.startswith(".derivedData") for part in relative_path.parts)
        ):
            continue
        if path.suffix.lower() not in {
            ".entitlements",
            ".md",
            ".plist",
            ".py",
            ".sh",
            ".swift",
            ".xcstrings",
            ".yml",
            ".yaml",
        }:
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeError:
            continue
        matched = [token for token in forbidden if token in text]
        if matched:
            violations.append(f"{path.relative_to(repo_root)}: {', '.join(matched)}")
    require(
        not violations,
        "retired release identity remains outside the documented wire compatibility boundary:\n"
        + "\n".join(violations),
    )


def check_public_repository_hygiene(repo_root: Path) -> None:
    """Reject credentials and machine- or account-specific configuration."""

    forbidden_patterns = {
        "absolute macOS home path": re.compile(r"/Users/[^/\s]+/"),
        "absolute Linux home path": re.compile(r"/home/[^/\s]+/"),
        "committed Apple development team": re.compile(
            r"\bDEVELOPMENT_TEAM\s*[:=]\s*[A-Z0-9]{10}\b"
        ),
        "hard-coded team-prefixed access group": re.compile(
            r"[\"'][A-Z0-9]{10}\.[a-z][A-Za-z0-9.-]+[\"']"
        ),
        "private key material": re.compile(r"-----BEGIN(?: [A-Z]+)? PRIVATE KEY-----"),
        "high-confidence access token": re.compile(
            r"(?:AKIA[0-9A-Z]{16}|github_pat_[A-Za-z0-9_]{20,}|"
            r"gh[pousr]_[A-Za-z0-9]{20,}|sk-(?:proj|svcacct)-[A-Za-z0-9_-]{20,}|"
            r"xox[baprs]-[A-Za-z0-9-]{20,}|AIza[0-9A-Za-z_-]{30,}|"
            r"ops_[A-Za-z0-9_-]{20,})"
        ),
    }
    email_pattern = re.compile(
        r"\b[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@"
        r"([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)\b"
    )
    allowed_email_domains = {"example.com", "example.net", "example.org"}
    ignored_parts = {".git", ".build", "artifacts"}
    ignored_paths = {
        Path("Configuration/Local.xcconfig"),
        Path("scripts/check_apple_project.py"),
        Path("SlopLink/Resources/mermaid.tiny-11.16.0.js"),
        Path("SlopLink/Resources/Mermaid-LICENSE.txt"),
        Path("SlopLink/Resources/SwiftTerm-LICENSE.txt"),
    }
    text_suffixes = {
        ".entitlements",
        ".md",
        ".pbxproj",
        ".plist",
        ".py",
        ".sh",
        ".swift",
        ".xcconfig",
        ".xcstrings",
        ".yml",
        ".yaml",
    }
    violations: list[str] = []
    for path in repo_root.rglob("*"):
        relative_path = path.relative_to(repo_root)
        if (
            not path.is_file()
            or relative_path in ignored_paths
            or any(
                part in ignored_parts or part.startswith(".derivedData")
                for part in relative_path.parts
            )
            or path.suffix.lower() not in text_suffixes
        ):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeError:
            continue
        for description, pattern in forbidden_patterns.items():
            if pattern.search(text):
                violations.append(f"{relative_path}: {description}")
        disallowed_domains = sorted(
            {
                match.group(1).casefold()
                for match in email_pattern.finditer(text)
                if match.group(1).casefold() not in allowed_email_domains
                and not match.group(1).casefold().endswith(".test")
            }
        )
        if disallowed_domains:
            violations.append(f"{relative_path}: personal or operational email address")

    require(
        not violations,
        "public repository hygiene check failed:\n" + "\n".join(violations),
    )


def check_strict_release_invariants(repo_root: Path) -> None:
    """Validate release-only self-hosting and upgrade-safety boundaries."""

    app_surface_paths = [
        *sorted((repo_root / "SlopLink").rglob("*.swift")),
        repo_root / "SlopLink/Resources/Info.plist",
        repo_root / "SlopLink/Resources/Localizable.xcstrings",
        repo_root / "SlopLink/Resources/PrivacyInfo.xcprivacy",
        repo_root / "project.yml",
    ]
    forbidden_tokens = (
        "tailscale",
        "setup.sloplink.app",
        "sloplink-bootstrap",
        "sloplinkbootstrapbaseurl",
        "sloplinkhostreleaseurl",
        "sloplinkhostreleasesha256",
        "cloudprovisioningservice",
        "bootstrapsessionservice",
        "scan pairing qr",
        '"qrcode"',
    )
    violations: list[str] = []
    for path in app_surface_paths:
        text = path.read_text(encoding="utf-8").casefold()
        matched = [token for token in forbidden_tokens if token in text]
        if matched:
            violations.append(
                f"{path.relative_to(repo_root)}: {', '.join(matched)}"
            )
    require(
        not violations,
        "strict self-hosted release surfaces contain retired setup, VPN, or QR contracts:\n"
        + "\n".join(violations),
    )

    for removed_path in (
        "SlopLink/Models/OnboardingModels.swift",
        "SlopLink/Services/BootstrapSessionService.swift",
        "SlopLink/Services/CloudProvisioningService.swift",
        "SlopLink/Views/Onboarding/OnboardingFlowView.swift",
    ):
        require(
            not (repo_root / removed_path).exists(),
            f"strict release still contains retired onboarding source: {removed_path}",
        )

    project_spec = (repo_root / "project.yml").read_text(encoding="utf-8")
    require(
        "NSCameraUsageDescription" not in project_spec
        and "AVFoundation.framework" not in project_spec,
        "strict release must not request camera access or link the removed QR scanner framework",
    )

    app_model = (repo_root / "SlopLink/App/AppModel.swift").read_text(encoding="utf-8")
    root_view = (repo_root / "SlopLink/Views/SlopLinkRootView.swift").read_text(
        encoding="utf-8"
    )
    pairing_view = (
        repo_root / "SlopLink/Views/Settings/PairingView.swift"
    ).read_text(encoding="utf-8")
    require(
        "if requiresPairing" not in app_model
        and '"No Hosts Connected"' in root_view
        and '"hosts-empty-add-button"' in root_view,
        "strict release must open the normal empty Hosts surface before Add Host",
    )
    require(
        '"Host address"' in pairing_view
        and '"Pairing code"' in pairing_view
        and "12-character" in pairing_view
        and "t3PairingLink" in pairing_view,
        "strict release must retain direct HTTPS and T3 pairing-link support",
    )

    required_ui_tests = (
        "testAddHostExplainsDirectT3Pairing",
        "testAddHostFormSupportsAccessibilityTextSize",
        "testFirstLaunchShowsEmptyHostsBeforeDirectAddHostForm",
    )
    verify_plan = json.dumps(
        load_json(repo_root / "TestPlans/SlopLinkVerify.xctestplan"),
        sort_keys=True,
    )
    verify_script = (repo_root / "scripts/verify_ipados.sh").read_text(
        encoding="utf-8"
    )
    for test_name in required_ui_tests:
        require(
            test_name in verify_plan and test_name in verify_script,
            f"strict release fast lane is missing required UI regression: {test_name}",
        )


def check_project(repo_root: Path) -> list[str]:
    warnings: list[str] = []
    project_spec_path = repo_root / "project.yml"
    try:
        project_spec = project_spec_path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        raise ProjectError(f"could not read {project_spec_path}: {error}") from error

    base_configuration = (
        repo_root / "Configuration/Base.xcconfig"
    ).read_text(encoding="utf-8")
    for expected_default in (
        f"SLOPLINK_BUNDLE_ID = {APP_BUNDLE_ID}",
        f"SLOPLINK_KEYCHAIN_GROUP = {KEYCHAIN_GROUP}",
        f"SLOPLINK_STORAGE_NAMESPACE = {STORAGE_NAMESPACE}",
        '#include? "Local.xcconfig"',
    ):
        require(
            expected_default in base_configuration,
            f"public build configuration is missing: {expected_default}",
        )
    require(
        "Debug: Configuration/Base.xcconfig" in project_spec
        and "Release: Configuration/Base.xcconfig" in project_spec,
        "project.yml must use the public base configuration for every build",
    )

    require('iOS: "27.0"' in project_spec, "project.yml must target iPadOS/iOS 27.0")
    require(
        project_spec.count('TARGETED_DEVICE_FAMILY: "2"') >= 2,
        "project.yml must explicitly keep the global and app device family iPad-only",
    )
    require(
        "DEVELOPMENT_TEAM:" not in project_spec,
        "project.yml must not commit an Apple development team",
    )
    require("CODE_SIGN_STYLE: Automatic" in project_spec, "automatic signing is required")
    require("SUPPORTS_MACCATALYST: NO" in project_spec, "Mac Catalyst must remain disabled")
    require(
        "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD: NO" in project_spec,
        "Designed-for-iPad-on-Mac distribution must remain disabled",
    )
    require(
        "PRODUCT_BUNDLE_IDENTIFIER: $(SLOPLINK_BUNDLE_ID)" in project_spec,
        "the SlopLink app must use the configurable public bundle identifier",
    )
    require("CFBundleDisplayName: SlopLink" in project_spec, "the public app name must be SlopLink")
    require(
        f'MARKETING_VERSION: "{MARKETING_VERSION}"' in project_spec,
        f"the marketing version must be {MARKETING_VERSION}",
    )
    require(
        "ASSETCATALOG_COMPILER_APPICON_NAME: SlopLink" in project_spec,
        "the SlopLink Icon Composer document must be the app icon",
    )
    require(
        "postGenCommand: python3 scripts/finalize_xcode_project.py" in project_spec,
        "project.yml must deterministically finalize nested Xcode capability metadata",
    )
    require("com.apple.Keychain" in project_spec, "project.yml is missing the Keychain capability")
    for unused in (
        "com.apple.ApplicationGroups",
        "com.apple.AssociatedDomains",
        "com.apple.CloudKit",
        "com.apple.iCloud",
        "com.apple.SignInWithApple",
    ):
        require(unused not in project_spec, f"unused capability must not be enabled: {unused}")

    generated_project = (repo_root / "SlopLink.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    require(
        'SystemCapabilities = "' not in generated_project,
        "generated capability dictionaries must not be serialized as quoted strings",
    )
    require(
        generated_project.count("SystemCapabilities = {") == 1,
        "the generated app target must declare one SystemCapabilities dictionary",
    )
    for capability, expected_count in (("com.apple.Keychain = {", 1),):
        require(
            generated_project.count(capability) == expected_count,
            f"generated project capability count drifted for {capability.removesuffix(' = {')}",
        )

    mermaid_resource = repo_root / "SlopLink/Resources" / MERMAID_RESOURCE_NAME
    require(mermaid_resource.is_file(), "the bundled Mermaid renderer is missing")
    require(
        hashlib.sha256(mermaid_resource.read_bytes()).hexdigest() == MERMAID_RESOURCE_SHA256,
        "the bundled Mermaid renderer does not match the pinned 11.16.0 artifact",
    )
    mermaid_license = repo_root / "SlopLink/Resources" / MERMAID_LICENSE_NAME
    require(mermaid_license.is_file(), "the bundled Mermaid renderer license is missing")
    for resource_name in (MERMAID_RESOURCE_NAME, MERMAID_LICENSE_NAME):
        require(
            f"{resource_name} in Resources" in generated_project,
            f"the generated project does not copy {resource_name} into the app bundle",
        )

    markdown_renderer = (
        repo_root / "SlopLink/Views/Thread/ChatMarkdownView.swift"
    ).read_text(encoding="utf-8")
    require(
        MERMAID_FORBIDDEN_CDN not in markdown_renderer,
        "Mermaid rendering must not load code from jsDelivr at runtime",
    )
    require(
        MERMAID_RESOURCE_NAME.removesuffix(".js") in markdown_renderer,
        "ChatMarkdownView must load the pinned bundled Mermaid renderer",
    )

    app_info = load_plist(repo_root / "SlopLink/Resources/Info.plist")
    app_entitlements = load_plist(repo_root / "SlopLink/SlopLink.entitlements")
    privacy_manifest = load_plist(repo_root / "SlopLink/Resources/PrivacyInfo.xcprivacy")

    require(app_info.get("CFBundleDisplayName") == "SlopLink", "Info.plist display name must be SlopLink")
    require(
        app_info.get("CFBundleShortVersionString") in {MARKETING_VERSION, "$(MARKETING_VERSION)"},
        f"Info.plist marketing version must resolve to {MARKETING_VERSION}",
    )
    require("UIRequiresFullScreen" not in app_info, "deprecated UIRequiresFullScreen must not return")
    require(isinstance(app_info.get("UILaunchScreen"), dict), "the app needs the modern UILaunchScreen dictionary")
    scene_manifest = app_info.get("UIApplicationSceneManifest")
    require(
        isinstance(scene_manifest, dict) and scene_manifest.get("UIApplicationSupportsMultipleScenes") is True,
        "iPad multi-window support must remain enabled",
    )
    orientations = app_info.get("UISupportedInterfaceOrientations~ipad")
    require(
        isinstance(orientations, list)
        and set(orientations)
        == {
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationPortraitUpsideDown",
            "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
        },
        "the app must support all four iPad orientations",
    )
    require(
        "UISupportedInterfaceOrientations" not in app_info,
        "use only the iPad-qualified orientation key in this iPad-only app",
    )
    require("UIBackgroundModes" not in app_info, "unused background modes must not return")
    require(
        app_info.get("ITSAppUsesNonExemptEncryption") is False,
        "SlopLink uses only Apple OS-provided encryption and must declare the documentation exemption",
    )
    for key in (
        "NSFaceIDUsageDescription",
        "NSLocalNetworkUsageDescription",
        "NSMicrophoneUsageDescription",
        "NSSpeechRecognitionUsageDescription",
    ):
        require("SlopLink" in str(app_info.get(key, "")), f"{key} must use SlopLink branding")
    for removed_key in (
        "SlopLinkBootstrapBaseURL",
        "SlopLinkHostReleaseURL",
        "SlopLinkHostReleaseSHA256",
    ):
        require(removed_key not in app_info, f"Info.plist still contains removed setup key {removed_key}")
    require(
        app_info.get("SlopLinkKeychainAccessGroup")
        == "$(AppIdentifierPrefix)$(SLOPLINK_KEYCHAIN_GROUP)",
        "the app must derive its Keychain access group from local build settings",
    )
    require(
        app_info.get("SlopLinkStorageNamespace") == "$(SLOPLINK_STORAGE_NAMESPACE)",
        "the app must derive its storage namespace from local build settings",
    )

    expected_source_group = ["$(AppIdentifierPrefix)$(SLOPLINK_KEYCHAIN_GROUP)"]
    require(
        app_entitlements.get("keychain-access-groups") == expected_source_group,
        "the app must use only the SlopLink shared Keychain group",
    )
    require("aps-environment" not in app_entitlements, "the app must not request APNs")
    for entitlements in (app_entitlements,):
        for unused_key in (
            "com.apple.security.application-groups",
            "com.apple.developer.associated-domains",
            "com.apple.developer.icloud-container-identifiers",
            "com.apple.developer.applesignin",
        ):
            require(unused_key not in entitlements, f"unused entitlement must not be enabled: {unused_key}")
    require(privacy_manifest.get("NSPrivacyTracking") is False, "privacy manifest must explicitly disable tracking")
    collected_data_types = privacy_manifest.get("NSPrivacyCollectedDataTypes")
    require(
        isinstance(collected_data_types, list),
        "privacy manifest collected data types must be an array",
    )
    collected_declarations: dict[str, dict[str, Any]] = {}
    for declaration in collected_data_types:
        require(
            isinstance(declaration, dict),
            "each privacy collected data declaration must be a dictionary",
        )
        data_type = declaration.get("NSPrivacyCollectedDataType")
        require(
            isinstance(data_type, str) and data_type in PRIVACY_COLLECTED_DATA_TYPES,
            f"privacy manifest contains an unexpected collected data type: {data_type}",
        )
        require(
            data_type not in collected_declarations,
            f"privacy manifest repeats collected data type: {data_type}",
        )
        require(
            declaration.get("NSPrivacyCollectedDataTypeLinked") is True,
            f"{data_type} must remain linked to the tester or paired device",
        )
        require(
            declaration.get("NSPrivacyCollectedDataTypeTracking") is False,
            f"{data_type} must explicitly disable tracking",
        )
        require(
            declaration.get("NSPrivacyCollectedDataTypePurposes")
            == PRIVACY_APP_FUNCTIONALITY_PURPOSE,
            f"{data_type} must be used only for App Functionality",
        )
        collected_declarations[data_type] = declaration
    require(
        set(collected_declarations) == PRIVACY_COLLECTED_DATA_TYPES,
        "privacy manifest collected data inventory is incomplete",
    )
    accessed_api_types = privacy_manifest.get("NSPrivacyAccessedAPITypes", [])
    user_defaults_declarations = [
        declaration
        for declaration in accessed_api_types
        if isinstance(declaration, dict)
        and declaration.get("NSPrivacyAccessedAPIType")
        == "NSPrivacyAccessedAPICategoryUserDefaults"
    ]
    require(
        len(user_defaults_declarations) == 1
        and user_defaults_declarations[0].get("NSPrivacyAccessedAPITypeReasons")
        == ["CA92.1"],
        "privacy manifest must declare CA92.1 for app-owned UserDefaults preferences",
    )

    icon_root = repo_root / "SlopLink/Resources/SlopLink.icon"
    icon_metadata = load_json(icon_root / "icon.json")
    require(icon_metadata.get("fill", {}).get("solid") == ICON_FILL, "SlopLink icon background must be Midnight")
    groups = icon_metadata.get("groups")
    require(isinstance(groups, list) and len(groups) == 1, "SlopLink icon must contain one Ribbon S group")
    layers = groups[0].get("layers", []) if isinstance(groups[0], dict) else []
    layer_names = {layer.get("image-name") for layer in layers if isinstance(layer, dict)}
    require(
        layer_names == {"SlopLinkBlue.svg", "SlopLinkCyan.svg"},
        "SlopLink icon must contain the canonical electric-blue S and cyan route layers",
    )
    require(
        icon_metadata.get("supported-platforms", {}).get("squares") == "shared",
        "Icon Composer must provide the shared square renditions used by iPadOS",
    )
    for filename in layer_names:
        require((icon_root / "Assets" / filename).is_file(), f"SlopLink icon asset is missing: {filename}")
    require(
        not (repo_root / "SlopLink/Resources/Assets.xcassets/AppIcon.appiconset").exists(),
        "remove the legacy asset-catalog app icon when using Icon Composer",
    )

    marketing_icon = repo_root / "brand/SlopLink-Marketing-1024.png"
    require(marketing_icon.is_file(), "the flattened 1024x1024 SlopLink marketing icon is missing")
    require(png_size(marketing_icon) == (1024, 1024), "the SlopLink marketing icon must be 1024x1024")

    scheme = (repo_root / "SlopLink.xcodeproj/xcshareddata/xcschemes/SlopLink.xcscheme").read_text(
        encoding="utf-8"
    )
    for plan in ("SlopLinkVerify", "SlopLinkAlpha", "SlopLinkLive", "SlopLinkAll"):
        load_json(repo_root / f"TestPlans/{plan}.xctestplan")
        require(
            f"container:TestPlans/{plan}.xctestplan" in scheme,
            f"the shared scheme is missing the {plan} test plan",
        )
    check_no_retired_release_identity(repo_root)
    check_public_repository_hygiene(repo_root)
    return warnings


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument(
        "--strict",
        action="store_true",
        help="validate release-only self-hosting, migration, and focused-test invariants",
    )
    arguments = parser.parse_args()
    try:
        repo_root = arguments.repo_root.resolve()
        warnings = check_project(repo_root)
        if arguments.strict:
            check_strict_release_invariants(repo_root)
    except (OSError, ProjectError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    for warning in warnings:
        print(f"warning: {warning}", file=sys.stderr)
    if arguments.strict and warnings:
        print(f"error: {len(warnings)} release-readiness warning(s) remain", file=sys.stderr)
        return 1
    mode = "strict release" if arguments.strict else "standard"
    print(
        f"SlopLink Apple project contract check passed in {mode} mode "
        f"with {len(warnings)} release warning(s)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Finalize XcodeGen output that 2.45.4 cannot represent natively.

Xcode stores target capability declarations as nested dictionaries in
TargetAttributes. XcodeGen 2.45.4 accepts nested YAML there but serializes the
value as a quoted Swift dictionary description. This script is invoked by
project.yml's postGenCommand, so the generated project remains deterministic
and project.yml remains the source of truth.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path


PROJECT_PATH = Path("SlopLink.xcodeproj/project.pbxproj")
CAPABILITIES = {
    "SlopLink": ("com.apple.Keychain",),
}


class FinalizeError(Exception):
    pass


def target_ids(project: str) -> dict[str, str]:
    section_match = re.search(
        r"/\* Begin PBXNativeTarget section \*/(?P<body>.*?)"
        r"/\* End PBXNativeTarget section \*/",
        project,
        re.DOTALL,
    )
    if section_match is None:
        raise FinalizeError("PBXNativeTarget section is missing")

    result: dict[str, str] = {}
    for identifier, comment, body in re.findall(
        r"^\s*([A-F0-9]{24}) /\* ([^*]+) \*/ = \{(?P<body>.*?)^\s*\};",
        section_match.group("body"),
        re.MULTILINE | re.DOTALL,
    ):
        name_match = re.search(r"^\s*name = ([^;]+);$", body, re.MULTILINE)
        name = name_match.group(1).strip('"') if name_match else comment.strip()
        result[name] = identifier
    return result


def capability_text(capabilities: tuple[str, ...]) -> str:
    lines = ["\t\t\t\t\t\tSystemCapabilities = {"]
    for capability in capabilities:
        lines.extend(
            (
                f"\t\t\t\t\t\t\t{capability} = {{",
                "\t\t\t\t\t\t\t\tenabled = 1;",
                "\t\t\t\t\t\t\t};",
            )
        )
    lines.append("\t\t\t\t\t\t};")
    return "\n".join(lines)


def replace_target_capabilities(
    project: str,
    identifier: str,
    capabilities: tuple[str, ...],
) -> str:
    pattern = re.compile(
        rf"(?P<start>^\t{{5}}{re.escape(identifier)} = \{{\n)"
        r"(?P<body>.*?)"
        r"(?P<end>^\t{5}\};)",
        re.MULTILINE | re.DOTALL,
    )
    match = pattern.search(project)
    if match is None:
        raise FinalizeError(f"TargetAttributes entry {identifier} is missing")

    body = re.sub(
        r"^\s*SystemCapabilities = .*?;\n",
        "",
        match.group("body"),
        count=1,
        flags=re.MULTILINE,
    )
    provisioning_line = re.search(
        r"^\s*ProvisioningStyle = Automatic;\n",
        body,
        re.MULTILINE,
    )
    if provisioning_line is None:
        raise FinalizeError(f"automatic signing entry is missing for {identifier}")
    insertion = provisioning_line.end()
    body = body[:insertion] + capability_text(capabilities) + "\n" + body[insertion:]
    return project[: match.start()] + match.group("start") + body + match.group("end") + project[match.end() :]


def main() -> int:
    try:
        project = PROJECT_PATH.read_text(encoding="utf-8")
        ids = target_ids(project)
        for target, capabilities in CAPABILITIES.items():
            identifier = ids.get(target)
            if identifier is None:
                raise FinalizeError(f"native target {target} is missing")
            project = replace_target_capabilities(project, identifier, capabilities)
        PROJECT_PATH.write_text(project, encoding="utf-8")
    except (OSError, UnicodeError, FinalizeError) as error:
        print(f"error: could not finalize generated Xcode project: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

# SlopLink app agent instructions

## Project source of truth

- `project.yml` is the source of truth for the Xcode project. Regenerate the committed `SlopLink.xcodeproj` with XcodeGen and never hand-edit `project.pbxproj`. XcodeGen automatically runs the declared deterministic post-generation finalizer for nested capability metadata.
- Keep the repository, project, target, module, scheme, and local directory names aligned with the public SlopLink product name.
- Run `python3 scripts/check_apple_project.py` for normal changes and the strict check plus `scripts/check_apple_archive.py` before TestFlight distribution.

## iPad validation

- Use an Xcode iPad simulator by default for builds, tests, UI checks, accessibility checks, and visual validation.
- Use the physical iPad only when a new or changed code path depends on device-only behavior or otherwise cannot be tested fully in the Xcode simulator.
- A missing or stopped simulator is not, by itself, a reason to use the physical iPad. Create, boot, or repair the appropriate simulator first.
- Before using the physical iPad, state which code path cannot be validated fully in the simulator and why.

## Release safety

- Never print, commit, upload, or otherwise expose Apple signing material, APNs keys, App Store Connect credentials, host-signing keys, cloud-provider tokens, or release-manifest signing keys.
- Do not add hosted setup-service, managed provisioning, or VPN-specific release metadata to the app. Users own and operate their host, HTTPS endpoint, and network access.
- Preserve unrelated local changes. Inspect the worktree before editing and do not overwrite user-owned work.
- Preserve the repository's configured signed-commit policy. Do not amend, rewrite, force-push, commit, or push unless the user explicitly requests it.

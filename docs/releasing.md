# Releasing

Release configuration is intentionally local. The repository does not contain
an Apple development team, production bundle identifier, signing certificate,
provisioning profile, or App Store Connect credential.

## Configure identity

Copy `Configuration/Local.xcconfig.example` to the ignored
`Configuration/Local.xcconfig` file. Set a development team, app bundle
identifier, shared Keychain group, and storage namespace registered to the
same Apple account.

For automated builds, the archive checker accepts equivalent environment
variables:

- `SLOPLINK_DEVELOPMENT_TEAM`
- `SLOPLINK_BUNDLE_ID`
- `SLOPLINK_KEYCHAIN_GROUP`

## Validate

Before distributing a build:

```sh
python3 scripts/check_apple_project.py --strict
python3 scripts/check_apple_archive.py /path/to/SlopLink.xcarchive \
  --app-store-export /path/to/export
```

The first command validates the generated project, entitlements, privacy
manifest, resources, self-hosting boundary, and public-repository hygiene. The
second validates the exported app signature, identifiers, Keychain group,
version, platform, and package structure.

Run `scripts/check_apple_archive.py` only against an exported distribution
artifact. Never copy signing material into the repository to make validation
pass.

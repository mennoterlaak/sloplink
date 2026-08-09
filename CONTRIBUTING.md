# Contributing to SlopLink

Thank you for improving SlopLink. Keep changes focused, testable, and safe for
self-hosted environments.

## Development workflow

1. Install the requirements listed in the README.
2. Run `make project` after changing `project.yml` or adding source files.
3. Run `make format` before review.
4. Run `make check` and the smallest relevant test lane.
5. Run `make test-extended` for changes that affect shared state, navigation,
   transport behavior, persistence, or UI interaction.

The Xcode project is generated. Edit `project.yml`, never
`project.pbxproj` directly.

## Compatibility boundary

SlopLink targets the stock T3 Code environment APIs. Contributions should not
introduce a SlopLink proxy, hosted provisioning, cloud-provider setup, or
private host extensions. Keep compatibility logic inside the T3 service and
adapter layers so views continue to depend on typed workspace models.

## Swift style

- Prefer small, intention-revealing types and functions.
- Model invalid states out of the type system where practical.
- Keep transport decoding at service boundaries and expose typed domain data to views.
- Use structured concurrency and preserve actor isolation.
- Add comments for constraints and tradeoffs, not line-by-line narration.
- Keep user-visible text localizable and accessibility identifiers stable.

The repository uses the `swift-format` bundled with Xcode and checks the rules
in `.swift-format`.

## Tests

New behavior should include deterministic unit or simulator coverage. Tests
that need a live host, fresh pairing code, or physical-device lifecycle
must explain their prerequisites and remain outside deterministic lanes.

Do not add real host addresses, credentials, Apple identifiers, local paths,
or personal configuration to fixtures.

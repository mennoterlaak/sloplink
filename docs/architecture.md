# Architecture

SlopLink keeps the iPad client, the T3 environment, and coding-agent providers
as separate trust domains.

```text
iPad UI -> AppModel -> T3 adapter -> authenticated T3 environment -> agent provider
             |              |
             |              +-> RPC events, terminal, files, and Git
             +-> Keychain-backed pairing and device identity
```

## Layers

`AppModel` is the main-actor state coordinator. It owns selection, connection
state, command dispatch, and projections consumed by SwiftUI. Views do not
decode T3 payloads or call transport primitives directly.

The T3 service layer translates HTTP, Effect RPC, and event-stream payloads
into the transport-independent models under `SlopLink/Models`. Reducers apply
incremental events and request authoritative snapshots when an event cannot be
reconciled safely.

Host credentials and device signing keys live in this-device-only Keychain
items. Project files, repositories, terminals, turns, and provider credentials
remain on the selected T3 environment.

## Failure model

- Sequence gaps trigger snapshot recovery instead of speculative state.
- Stale async results are rejected using selection and generation checks.
- Unsupported backend surfaces stay unavailable rather than being simulated.
- Local caches are treated as disposable projections, never authoritative state.

## Project generation

`project.yml` defines targets, capabilities, build settings, and schemes.
XcodeGen creates the committed project, followed by a deterministic finalizer
for nested capability metadata. Account-specific signing values belong only in
the ignored `Configuration/Local.xcconfig` file.

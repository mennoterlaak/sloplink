# Provider logo assets

These vector assets are vendored for offline native rendering and must not be template-tinted.

| Asset catalog name | T3 driver | Source | Appearance |
| --- | --- | --- | --- |
| `ProviderLogoCodex` | `codex` | SVGL OpenAI (`openai.svg`, `openai_dark.svg`) | Light and dark |
| `ProviderLogoClaude` | `claudeAgent` | SVGL Claude AI (`claude-ai-icon.svg`) | Fixed brand color |
| `ProviderLogoCursor` | `cursor` | SVGL Cursor raw routes (`cursor_light.svg`, `cursor_dark.svg`) | Light and dark |
| `ProviderLogoGrok` | `grok` | T3 `GrokIcon` in `apps/web/src/components/Icons.tsx` | Light and dark |
| `ProviderLogoOpenCode` | `opencode` | T3 `OpenCodeIcon` in `apps/web/src/components/Icons.tsx` | Light and dark |

T3 source snapshot: commit `887dd6e455bb969c1a0c9659a6bdf2baceac030d`.

Codex intentionally uses the OpenAI provider mark because that is T3's `PROVIDER_ICON_BY_PROVIDER` mapping. SVGL's separate Codex mark is not used.

SVGL routes were retrieved on 2026-07-31. OpenAI and Claude use SVGL's optimized SVG endpoint. Cursor uses the raw route because the optimized endpoint currently strips its CSS fill and makes both appearances black.

- https://svgl.app/library/openai.svg
- https://svgl.app/library/openai_dark.svg
- https://svgl.app/library/claude-ai-icon.svg
- https://svgl.app/library/cursor_light.svg
- https://svgl.app/library/cursor_dark.svg

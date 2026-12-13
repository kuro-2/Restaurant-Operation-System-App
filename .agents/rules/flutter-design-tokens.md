---
trigger: model_decision
description: Apply when writing or reviewing Flutter UI in apps/** or packages/design_tokens_kit/**.
globs: ["apps/**/*.dart", "packages/design_tokens_kit/**/*.dart"]
---

# Flutter design-token rules

- Import `package:material_ui/material_ui.dart` (and `package:cupertino_ui/cupertino_ui.dart` when needed).
  `package:flutter/material.dart` is deprecated in Flutter 3.50 and is blocked by the hook.
- Read every color, radius, spacing and font from `context.qsr` (a `QsrTokens` `ThemeExtension`):
  `context.qsr.magenta`, `context.qsr.ink`, `context.qsr.radiusLg`, `context.qsr.space4`, …
  No `Color(0x…)`, `Colors.*`, or magic numbers for radii in `apps/*/lib/features/**`.
- Brand overrides arrive at runtime as DTCG JSON (`customer_boot.theme`). Build themes only through
  `QsrThemeBuilder.fromDtcg(...)`; it rejects palettes that fail the contrast audit.
- Contrast: body text ≥ 4.5:1, large text / icons / focus rings ≥ 3:1 (`ContrastAuditor`, runs in `Isolate.run`).
- Touch targets ≥ 44 × 44 pt (iOS) / 48 × 48 dp (Android): use `QsrTapTarget` or `minimumSize: Size(48, 48)`.
- Motion: check `MediaQuery.disableAnimationsOf(context)`; `PipMascot` and carousels stop animating when true.
- Every icon-only button has a `tooltip` or `Semantics(label: …)`.
- Fonts: Baloo 2 (display) and Nunito Sans (body), bundled under `packages/design_tokens_kit/fonts/` when
  available; the theme falls back to the platform font otherwise.
- Food imagery uses `FoodArt(artKey)`; the mascot uses `PipMascot(mood: …)`. Don't add raster images
  without running `tools/asset_pipeline`.

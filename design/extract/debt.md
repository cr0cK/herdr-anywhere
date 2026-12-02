# Extraction debt

Computed from `inventory.json` (180 items, 0 files skipped). Rewritten by `studio extract`.

## Text styles: 27 distinct

| size | weight | family | uses | first at |
|---|---|---|---|---|
| 9.5 | 600 | - | 2 | app/lib/src/design_system/herdr_inputs.dart:144 |
| 9.5 | 700 | - | 1 | app/lib/src/design_system/chip_layout_metrics.dart:10 |
| 10 | 700 | - | 4 | app/lib/src/design_system/herdr_dialog.dart:86 |
| 10.5 | - | - | 1 | app/lib/src/design_system/herdr_surfaces.dart:428 |
| 11 | - | - | 4 | app/lib/src/design_system/herdr_data.dart:104 |
| 11 | - | Inter | 1 | app/lib/src/design_system/herdr_surfaces.dart:152 |
| 11 | 500 | - | 1 | app/lib/src/design_system/chip_layout_metrics.dart:20 |
| 11 | 600 | - | 7 | app/lib/src/design_system/herdr_buttons.dart:546 |
| 11 | 700 | - | 3 | app/lib/src/design_system/herdr_buttons.dart:644 |
| 11.5 | - | - | 1 | app/lib/src/design_system/herdr_inputs.dart:454 |
| 11.5 | - | Inter | 2 | app/lib/src/design_system/herdr_surfaces.dart:587 |
| 11.5 | 500 | - | 2 | app/lib/src/design_system/herdr_data.dart:125 |
| 11.5 | 600 | - | 1 | app/lib/src/design_system/herdr_inputs.dart:443 |
| 11.5 | 700 | - | 2 | app/lib/src/design_system/herdr_feedback.dart:230 |
| 12 | - | - | 1 | app/lib/src/design_system/herdr_feedback.dart:241 |
| 12 | - | JetBrains Mono | 2 | app/lib/src/design_system/herdr_theme.dart:80 |
| 12 | 500 | Inter | 1 | app/lib/src/design_system/herdr_data.dart:131 |
| 12 | 700 | - | 1 | app/lib/src/design_system/herdr_surfaces.dart:167 |
| 12.5 | - | - | 3 | app/lib/src/design_system/herdr_inputs.dart:176 |
| 12.5 | 600 | Inter | 2 | app/lib/src/design_system/herdr_surfaces.dart:564 |
| 13 | 700 | - | 2 | app/lib/src/design_system/herdr_surfaces.dart:441 |
| 15 | 700 | - | 2 | app/lib/src/design_system/herdr_dialog.dart:51 |
| 16 | 500 | - | 1 | app/lib/src/design_system/herdr_surfaces.dart:289 |
| ? | - | - | 1 | app/lib/src/design_system/herdr_scaffold.dart:181 |
| ? | 600 | - | 2 | app/lib/src/design_system/chip_layout_metrics.dart:32 |
| inherited | 700 | - | 1 | app/lib/src/design_system/herdr_inputs.dart:593 |
| ? | 700 | - | 1 | app/lib/src/design_system/herdr_surfaces.dart:260 |

## Spacing: 12 distinct values, 8 off the 4 px grid

| value | uses | grid |
|---|---|---|
| 1px | 1 | OFF |
| 2px | 6 | OFF |
| 3px | 1 | OFF |
| 4px | 4 | on |
| 5px | 3 | OFF |
| 6px | 26 | OFF |
| 8px | 30 | on |
| 10px | 16 | OFF |
| 12px | 12 | on |
| 14px | 11 | OFF |
| 16px | 1 | on |
| 18px | 1 | OFF |

## Near-duplicate colors: 3 groups

Alpha within 0.05 and CIEDE2000 below 3; a color near either of two others joins their group.

1. `#14b8a61c` (1), `#14b8a620` (1)
2. `#64748b18` (1), `#64748b20` (1)
3. `#e6edf3ff` (2), `#f2f4f7ff` (1), `#f6f8faff` (1), `#ffffffff` (3)

## Components with the same or nested parameters: 1 same, 7 nested

A component is nested in another when all its parameters are among the other's; `key` is not counted.

- same parameters: `HerdrDangerButton`, `HerdrDangerOutlineButton`, `HerdrPrimaryButton`, `HerdrSecondaryButton`
- `_DialogActionsGrid` is a subset of `HerdrAppBar`
- `_DialogActionsGrid` is a subset of `HerdrBanner`
- `_DialogActionsGrid` is a subset of `HerdrCliRow`
- `_DialogActionsGrid` is a subset of `HerdrFooterBar`
- `_DialogActionsGrid` is a subset of `HerdrModalDialog`
- `_EntitySwitchSegment` is a subset of `HerdrTopBarCellButton`
- `HerdrPeekBar` is a subset of `HerdrTelemetryBar`

## Expressions not resolved: 27

- length `_height` at app/lib/src/design_system/herdr_scaffold.dart:75
- color `Color.alphaBlend(selBg, surface)` at app/lib/src/design_system/herdr_theme.dart:189
- color `Color.alphaBlend(tokens.accBg, tokens.surfaceElevated)` at app/lib/src/design_system/herdr_buttons.dart:604, app/lib/src/design_system/herdr_inputs.dart:397
- color `Colors.black54` at app/lib/src/design_system/herdr_dialog.dart:338
- text-style fontSize `compact ? 10.5 : 11` at app/lib/src/design_system/herdr_scaffold.dart:181
- text-style fontSize `compact ? 11 : 12.5` at app/lib/src/design_system/chip_layout_metrics.dart:32
- length `compact ? 8 : 9` at app/lib/src/design_system/herdr_buttons.dart:512
- length `compact ? HerdrSpacing.space8 : HerdrSpacing.space10` at app/lib/src/design_system/herdr_buttons.dart:616, app/lib/src/design_system/herdr_surfaces.dart:395
- text-style fontSize `effectiveCompact ? 11 : 12` at app/lib/src/design_system/herdr_buttons.dart:291
- color `foregroundColor.withValues(alpha: 0.04)` at app/lib/src/design_system/herdr_buttons.dart:45
- color `foregroundColor.withValues(alpha: 0.06)` at app/lib/src/design_system/herdr_buttons.dart:41
- length `hasClose ? 0 : HerdrSpacing.space10` at app/lib/src/design_system/herdr_surfaces.dart:247
- length `headerHeight` at app/lib/src/design_system/herdr_surfaces.dart:284, app/lib/src/design_system/herdr_surfaces.dart:285
- length `i == 0 ? HerdrSpacing.space12 : spacing` at app/lib/src/design_system/herdr_inputs.dart:527
- length `isCompact ? 6 : 9` at app/lib/src/design_system/herdr_inputs.dart:201, app/lib/src/design_system/herdr_inputs.dart:283
- length `isCompact ? HerdrSpacing.space10 : HerdrSpacing.space12` at app/lib/src/design_system/herdr_buttons.dart:918
- text-style letterSpacing `isSheetTitle ? 0.42 : 0.63` at app/lib/src/design_system/herdr_surfaces.dart:260
- text-style fontSize `isSheetTitle ? 11.5 : 10.5` at app/lib/src/design_system/herdr_surfaces.dart:260
- radius `radius` at app/lib/src/design_system/herdr_buttons.dart:57
- length `size` at app/lib/src/design_system/herdr_icons.dart:43, app/lib/src/design_system/herdr_icons.dart:44
- color `tokens.accent.withValues(alpha: 0.28)` at app/lib/src/design_system/herdr_theme.dart:431
- radius `tokens.radiusBanner` at app/lib/src/design_system/herdr_feedback.dart:294
- radius `tokens.radiusCard` at app/lib/src/design_system/herdr_surfaces.dart:35
- radius `tokens.radiusControl` at app/lib/src/design_system/herdr_buttons.dart:838, app/lib/src/design_system/herdr_data.dart:32, app/lib/src/design_system/herdr_inputs.dart:85, app/lib/src/design_system/herdr_inputs.dart:279, app/lib/src/design_system/herdr_inputs.dart:421 and 2 more
- radius `tokens.radiusControlCompact` at app/lib/src/design_system/herdr_buttons.dart:564, app/lib/src/design_system/herdr_buttons.dart:659, app/lib/src/design_system/herdr_buttons.dart:797
- radius `tokens.radiusModal` at app/lib/src/design_system/herdr_dialog.dart:215, app/lib/src/design_system/herdr_theme.dart:448
- radius `tokens.radiusPill` at app/lib/src/design_system/herdr_feedback.dart:141

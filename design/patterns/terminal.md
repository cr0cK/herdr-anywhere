---
component: Terminal
provenance:
  source: proposed
---

# Terminal

## Purpose

Shows a pane's terminal output in monospace on the terminal surface: a short read-only preview, or the full output with scrollback.

## Use when

A pane's output is shown inline in a feed or card (preview), or as the whole screen of a pane (full).

## Do not use when

Text is not terminal output (use a Text), or the output must be edited in place (use a TextField for the input).

## Anatomy

An optional RAW indicator, the output lines, then the prompt line with its cursor. Text comes from the `lines` prop, filled from the pane entity's preview field.

## Variants

- `form`: `preview` (default; the last few lines, inline, pressable as a whole, opens the pane) and `full` (all lines, scrollable).

## States

- `live` (default): output is current; the prompt line and cursor are shown.
- `closed`: the pane was closed; the last output is dimmed, followed by "Pane closed", and no prompt.
- `error`: output cannot be read; only "Preview unavailable" is shown.

## Behavior

Preview keeps the last four lines and cuts long lines with an ellipsis; pressing it runs `onPress`. Full never wraps: long lines scroll horizontally, history scrolls vertically. `raw` shows a RAW tag while the pane takes raw input.

## Accessibility

The preview is a button named by `label`. The full output is a focusable log region named by `label`, so the keyboard can scroll it. The cursor is decorative. The RAW tag is text, not color.

## Layer

Base.

## Adaptation

Fills the width of its container; the full form fills its height.

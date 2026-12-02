---
component: SegmentedControl
provenance:
  source: proposed
---

# SegmentedControl

## Purpose

A joined row of 2 to 4 mutually exclusive choices where exactly one is selected.

## Use when

- A form picks one method among a few (auth method: Tailscale SSH, Private key, Password).
- A source or a filter switches a view in place (key import: Paste, File; feed: Agents, Shells).

## Do not use when

More than 4 options (use a list), several options may be on together (use Chips), or the choice is an on/off setting (use a Switch).

## Anatomy

A bordered row holding 2 to 4 Chip kind=action in the segments slot, sharing the width equally. Each segment is at least 48px high.

## Variants

None.

## States

default. The selected segment is the Chip in state selected: bold label and a thick underline, plus a check icon set on that Chip (icon=check). Exactly one segment is selected.

## Behavior

Pressing a segment selects it and deselects the others. A segment never wraps its label past its width; keep labels short.

## Accessibility

The row is a group; each segment is a button with aria-pressed, which carries the selected state. Selection is shown by check, weight and underline, never by color alone.

## Layer

Base.

## Adaptation

Stays on one row at every size class; the segments share the available width.

---
component: Segmented
provenance:
  source: proposed
---

# Segmented

## Purpose

Pick exactly one of two to four mutually exclusive options, shown side by side.

## Use when

The choice changes what the form or list below shows: host auth mode (Tailscale SSH, Private key, Password), feed filter (Agents, Shells), status filter, import mode (Paste, File).

## Do not use when

More than four options (use a Menu), several options can be on at once (use Chips), or the choice is an on/off setting (use a Switch).

## Anatomy

A joined row of equal-width segments, each a short label. The selected segment carries a check icon, a filled primary background and a thick bottom border: never color alone.

## Variants

None.

## States

default, disabled.

## Behavior

One segment is always selected; pressing another moves the selection, pressing the selected one does nothing. The options come as a comma-separated list, the selected one is named by value.

## Accessibility

A radiogroup named by label; each segment is a radio with aria-checked. Every segment is at least 48px tall and wide. Focus draws a ring inside the segment.

## Layer

Base.

## Adaptation

Segments share the width equally at every size class. Keep labels short; the control never wraps.

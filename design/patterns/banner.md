---
component: Banner
provenance:
  source: seed
---

# Banner

## Purpose

A thin message row that stays in the flow of the page and never outweighs its content.

## Use when

The page or a section has a state to report, with at most a compact action: secrets present, stale or offline data, a quarantined or corrupt vault, a sync error, reconnecting.

## Do not use when

The message is transient (use a Toast), or about one field (use a Status).

## Anatomy

An icon, a text, an optional compact outlined action, an optional dismissal control (the `dismiss` slot, an IconButton, only when the banner can be dismissed).

## Variants

`neutral` (default: raised surface, thin border), `info`, `success`, `warning`, `danger`. A tone tints only the border and the icon; the text stays neutral and the icon and text carry the meaning, never the color alone.

## States

default.

## Behavior

It stays until the condition ends or the user dismisses it. A banner that cannot be dismissed has no dismissal control.

## Accessibility

role=status; the text and the icon carry the message. The action and the dismissal control keep a 48px target.

## Layer

Base.

## Adaptation

The action and the dismissal control wrap under the text when the row is too narrow, at compact first.

---
component: LockedSheet
provenance:
  source: proposed
---

# LockedSheet

## Purpose

A panel at the bottom or side edge that the user cannot dismiss: it stays until one of its actions resolves it.

## Use when

A blocking step must be completed or answered before anything else (a passphrase, an unrecoverable error, a destructive confirmation).

## Do not use when

The user may walk away from the panel (use a Sheet).

## Anatomy

A header with the title, a scrollable body, and the actions. No close control.

## Variants

`placement`: `bottom` (default, full width at the bottom edge) or `side` (a panel of one large column
against the right edge, full height).

## States

default.

## Behavior

Not dismissible: no close control, no outside dismissal. Every action resolves the step; the actions are
nodes of the page, each at least 48 high. The body scrolls, the header and the actions stay in view.

## Accessibility

role=dialog, aria-modal, focus is trapped until an action resolves it, then returned.

## Layer

`drawer`.

## Adaptation

At compact and medium it stays at the bottom edge; at expanded it becomes a side panel.

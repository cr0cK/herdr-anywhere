---
component: Sheet
provenance:
  source: seed
---

# Sheet

## Purpose

A panel that slides up from the bottom edge.

## Use when

A short task or a choice is made on a small screen.

## Do not use when

The content needs the whole screen (use a page).

## Anatomy

A header with the title, a scrollable body, and the actions.

## Variants

`placement`: `bottom` (default, full width at the bottom edge) or `side` (a panel of one large column
against the right edge, full height).

## States

default.

## Behavior

Exactly one action dismisses it, when it is dismissible; the sheet draws no dismissal control of its
own, the action is a node of the page. The body scrolls, the header and the actions stay in view.

## Accessibility

role=dialog, aria-modal, focus is trapped and returned on close.

## Layer

`drawer`.

## Adaptation

The compact form of a Dialog; at compact and medium it stays at the bottom edge; at expanded it becomes a side panel.

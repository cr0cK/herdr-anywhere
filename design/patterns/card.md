---
component: Card
provenance:
  source: proposed
---

# Card

## Purpose

A flat, bordered surface that groups one record: a workspace, a pane group, a detail block.

## Use when

Several blocks belong together: a header, a body, an optional embedded terminal, footer actions (FEED-BY-WS, WS-DETAIL, FEED-INLINE-OPEN).

## Do not use when

The content is one line (use ListItem), or the block needs no boundary (use Section).

## Anatomy

A header (the `title` and the `header` slot), the `content` body, an optional `terminal` slot holding a Terminal, an optional `footer` separated by a thin border. The surface has a thin border, 0 radius, no elevation. An expandable card shows a 48px control (title and chevron) in place of the plain title.

## Variants

`flat` always shows its body. `expandable` shows only the header until expanded.

## States

default (collapsed when expandable), expanded, pressed, disabled.

## Behavior

The expand control toggles the body, terminal and footer; it reports `aria-expanded`. The header slot sits beside the control, never inside it.

## Accessibility

The card is a labelled section named by its title. The expand control is one button of at least `size.control.md`, with a visible focus ring. Nested actions stay separate targets.

## Layer

Base.

## Adaptation

A Grid places cards in columns of at least `size.column.md`.

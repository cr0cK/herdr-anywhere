---
component: Card
provenance:
  source: proposed
---

# Card

## Purpose

A flat surface with a 1px border that groups related content: a workspace, an agent, a key.

## Use when

Several blocks belong together: a summary, a record. Entity views render their `card` form with it.

## Do not use when

The content is one line (use ListItem). The card must hold buttons or fields: those cannot nest in a pressable card.

## Anatomy

An optional title, and the content slot. The border is `color.border` at `size.border.thin`, so the card stays visible on the light theme; there is no shadow.

## Variants

`flat` sits on the page and is not pressable. `pressable` is a link to a page, at least `size.control.md` high.

## States

default, pressed (surface raised).

## Behavior

A `pressable` card with a `navigate` action goes to its target as a whole. Without that action it renders as `flat`.

## Accessibility

A pressable card is one link, not many targets; its content is text and indicators only. Focus shows a `color.focus` ring.

## Layer

Base.

## Adaptation

A Grid places cards in columns of at least `size.column.md`.

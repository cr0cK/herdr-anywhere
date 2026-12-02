---
component: IconButton
provenance:
  source: seed
---

# Icon Button

## Purpose

An action drawn as an icon alone, where the icon is universal.

## Use when

A toolbar or a row needs a compact, well-known action: search, more, close, back.

## Do not use when

The meaning is not obvious from the icon alone (use a Button with a label).

## Anatomy

An icon, and a label that is its accessible name. With `label=visible`, the label is also drawn under the icon in the caption role.

## Variants

- `label`: `hidden` (default, icon alone) | `visible` (icon with its label beneath, for destinations such as NavBar items). The 48px minimum target is kept in both.

## States

default, pressed, disabled. Pressed (a toggle such as show/hide) exposes `aria-pressed` and is drawn with a thin border and a fill, never by color alone. With `label=visible`, pressed (selected) adds a thick indicator edge under the item.

## Behavior

Never the primary action of a page.

## Accessibility

The label is required: it is read by assistive technology and shown as a tooltip.

## Layer

Base.

## Adaptation

Same at every size class; the touch target never shrinks.

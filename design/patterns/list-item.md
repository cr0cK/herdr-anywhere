---
component: ListItem
provenance:
  source: seed
---

# List Item

## Purpose

One row of a list: a record or choice that can be opened, with its status and row actions.

## Use when

Records or choices are listed and one can be opened.

## Do not use when

The content is a card with several blocks (use Card).

## Anatomy

A pressable body (optional icon, title, optional subtitle, optional meta line in the mono `code` role for fingerprints and ids), an optional trailing slot (Chip, Status, Switch) and an optional actions slot (IconButtons, 48px). The row has a 1px border, small radius, and a 56px minimum height. Icon and text share one 12px inset.

## Variants

None.

## States

default, pressed, disabled.

## Behavior

The body is the target of the row's press action (a link when the action navigates, else a button). Trailing and actions are separate controls with their own targets. When the trailing slot does not fit beside the body, it wraps below it instead of squeezing the title.

## Accessibility

A single long title is truncated with the full text as its title attribute. A row without a press action is not focusable; its actions are.

## Layer

Base; inside a Menu it is a menu entry.

## Adaptation

Rows keep their height; the trailing slot wraps below the body when the width is short.

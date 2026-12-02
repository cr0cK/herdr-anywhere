---
component: ListItem
provenance:
  source: seed
---

# List Item

## Purpose

One row of a list, or the heading of a group of rows.

## Use when

Records or choices are listed and one can be opened or chosen (host switcher, agent list). Use the section variant to title a group (BLOCKED, ACTIVE & IDLE, a workspace).

## Do not use when

The content is a card with several blocks (use Card). Do not use a section row as a control: it is never pressable.

## Anatomy

An optional leading check (selected only), an optional icon, a title, an optional subtitle, meta line and tags, one trailing control and an optional chevron. A section row is the title alone.

## Variants

- kind: item (default), section. A section is a non-interactive heading row in caption type, muted; it takes only a title.
- subtitle: text (default), mono.

## States

default, pressed, selected, disabled. Selected is marked by a leading check icon and a thick left border in the primary color, never by color alone. Sections have no state.

## Behavior

The whole row is the target of its action; the trailing control has its own. Interactive rows keep a 48px minimum height. Section rows are skipped by focus and carry no action. A selected row is the current choice and exposes `aria-current`.

## Accessibility

A single long title is truncated with the full text as its title attribute. A section row is a level 3 heading so assistive technology can jump between groups. Selection is conveyed by the check and the border, and by `aria-current`.

## Layer

Base; inside a Menu it is a menu entry.

## Adaptation

Rows keep their height; the trailing control may move to the next line at compact.

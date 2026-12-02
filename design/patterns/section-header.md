---
component: SectionHeader
provenance:
  source: proposed
---

# Section Header

## Purpose

Names a group inside a list or a form and, when useful, folds it.

## Use when

Rows or fields are grouped: workspaces in the feed, form sections (Host, Authentication), key sections.

## Do not use when

The text is the title of a screen (use AppBar) or a one-off message (use Banner).

## Anatomy

A label in the `label` type role, an optional count in `caption` muted, an optional trailing action (one IconButton, 48px) and, when collapsible, a chevron at the end of the label area. The label area is at least 48px high.

## Variants

None.

## States

default (expanded), collapsed, pressed.

## Behavior

When collapsible, the whole label area is one button that toggles the group; the action beside it is a separate control. A long label is truncated, the count and chevron keep their size.

## Accessibility

A collapsible header is a button with `aria-expanded`; the chevron points down when expanded and right when collapsed (the icon itself carries the state, not a rotation). A plain header is a level 2 heading. The label is the full text in the title attribute when truncated.

## Layer

Base.

## Adaptation

Same at every size class; the label truncates when the width is short.

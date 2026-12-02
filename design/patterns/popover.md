---
component: Popover
provenance:
  source: proposed
---

# Popover

## Purpose

A titled panel anchored under its trigger, listing selectable rows.

## Use when

The user picks one scope or item among a few (host switcher, agents switcher) without leaving the page.

## Do not use when

The rows are plain actions (use Menu), the choice is a task (use Sheet), or an answer is required (use Dialog).

## Anatomy

A title, rows (ListItem, each at least `size.control.lg` high), and an optional footer of Buttons.

## Variants

None.

## States

default.

## Behavior

Opens under its trigger and covers the page below it. It draws no dismissal control: exactly one page node dismisses it (the scrim or outside tap, the trigger toggled, or a single Close Button in the footer). Choosing a row navigates or dismisses through the row's own action.

## Accessibility

role=dialog with the title as its name; focus moves in on open and returns to the trigger on close. The selected row is marked by a check icon and the text "Selected" in its trailing Status, never by color alone.

## Layer

`popover`.

## Adaptation

None: the panel keeps the trigger's left edge and is at most `size.column.lg` wide on every size class.

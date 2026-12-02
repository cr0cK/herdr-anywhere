---
component: Sheet
provenance:
  source: seed
---

# Sheet

## Purpose

A panel that slides up from the bottom edge: the compact form of a Dialog for a short task or prompt.

## Use when

A short task or a choice is made on a small screen: a credential prompt (password, passphrase, error), the first-connection host-key prompt, a pane preview, a triage choice.

## Do not use when

The content needs the whole screen (use a page).

## Anatomy

A title, a body in the `body` text role, and the actions: full-width 48px Buttons stacked in a column, the primary first.

## Variants

- `dismissible` (default): the person can leave without deciding.
- `blocking`: a decision is required (for example trust or refuse a changed host key); marked by a primary top border.

## States

default.

## Behavior

A `dismissible` Sheet has exactly one dismissal control: a Cancel or Close Button in `actions`, never also a close icon or a grabber. A `blocking` Sheet has none: the person must pick one of the decisions. The Sheet never draws a dismissal control of its own. One `primary` per Sheet. Content taller than 90% of the screen scrolls inside the Sheet.

## Accessibility

role=dialog, aria-modal, focus is trapped and returned on close. Actions are Buttons of at least `size.control.md`.

## Layer

`drawer`.

## Adaptation

The compact form of a Dialog; at medium and expanded it stays at the bottom edge.

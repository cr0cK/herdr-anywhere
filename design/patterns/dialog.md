---
component: Dialog
provenance:
  source: seed
---

# Dialog

## Purpose

A question or a short decision that blocks the page.

## Use when

A choice must be made before going on, a destructive action is confirmed, or a notice must be answered (the first-connection host-key prompt).

## Do not use when

The content is long or a form of more than three inputs (use a page).

## Anatomy

A title, a body in the `body` text role, and the actions: 48px Buttons in an equal-width row.

## Variants

- `confirm` (default): a question with a primary and a secondary decision.
- `destructive`: confirms an irreversible action; the confirming Button is `destructive`, the other `secondary`.
- `blocking`: an informational notice with two decisions (for example trust or refuse a host key); it is not dismissible.

## States

default.

## Behavior

A dismissible Dialog has exactly one dismissal control: a Cancel action in `actions`, never also a close icon. A `blocking` Dialog has none: the person must pick one of the decisions. The Dialog never draws a dismissal control of its own. One `primary` per Dialog.

## Accessibility

role=dialog (alertdialog for `destructive`), aria-modal, focus is trapped and returned on close. Actions are Buttons of at least `size.control.md`.

## Layer

`modal`.

## Adaptation

None: on a phone the Dialog stays centered and fills the width minus a small margin, so the body keeps a readable line length (45 characters or more).

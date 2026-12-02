---
component: LockedDialog
provenance:
  source: proposed
---

# LockedDialog

## Purpose

A Dialog the user cannot dismiss: every action moves the flow on.

## Use when

A passphrase is asked for a running connection, a key is in use, or any choice that must be made before the page can be used again.

## Do not use when

The user may back out (use a Dialog), or the content is long or a form of more than three inputs (use a page).

## Anatomy

A title, a body, an optional input (TextField, Switch), an optional inline error (a Status), and the actions. It draws no close control and its actions hold no dismiss Button.

## Variants

- `kind`: `default`, or `destructive` (danger top rule, role alertdialog).

## States

default.

## Behavior

No dismissal at all, not even Escape or a click outside. The error is a Status with its text and icon, shown under the input; it never relies on color alone.

## Accessibility

role=dialog (alertdialog when destructive), aria-modal, focus is trapped and moves to the input if any. The inline error is announced (role=alert). Footer actions are at least 48 high.

## Layer

`modal`, not dismissible.

## Adaptation

At compact it is drawn as a LockedSheet.

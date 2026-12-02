---
component: Dialog
provenance:
  source: seed
---

# Dialog

## Purpose

A question or a short task that blocks the page: credentials, a host key to trust, a deletion to confirm.

## Use when

A choice must be made before going on, a secret is asked (password, key passphrase), a host key is trusted or replaced, or a destructive action is confirmed.

## Do not use when

The content is long or a form of more than three inputs (use a page).

## Anatomy

A title, a body, an optional input (TextField, Switch), an optional inline error (a Status), and the actions. The dialog draws no close control: the dismiss action is a Button of the actions slot.

## Variants

- `dismissal`: `dismissible` (default) has exactly one dismiss Button in its actions; `locked` has none (a passphrase asked for a running connection, a key in use): every action moves the flow on.
- `kind`: `default`, or `destructive` (danger top rule, role alertdialog) for a deletion or a changed host key.

## States

default.

## Behavior

Exactly one action dismisses a dismissible dialog; a locked one has no dismissal at all, not even Escape. The error is a Status with its text and icon, shown under the input; it never relies on color alone.

## Accessibility

role=dialog (alertdialog when destructive), aria-modal, focus is trapped, moves to the input if any, and is returned on close. The inline error is announced (role=alert). Footer actions are at least 48 high.

## Layer

`modal`.

## Adaptation

At compact it is drawn as a Sheet.

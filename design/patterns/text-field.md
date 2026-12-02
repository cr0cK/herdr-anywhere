---
component: TextField
provenance:
  source: seed
---

# Text Field

## Purpose

Text typed or pasted by the person: one line, or several for a pasted block.

## Use when

A free value is asked: a title, a host, a password, a fingerprint, a pasted private key.

## Do not use when

The value is one of a few choices (use Chip or Switch).

## Anatomy

A label above, a box holding the input and an optional trailing `action` slot (an IconButton, 48), an optional helper, and an `error` slot below.

## Variants

- `lines`: `single` (default), `multi` (a textarea, `rows` default 6, for a private key).
- `font`: `sans` (default), `mono` (the `code` role, for fingerprints, addresses, keys).
- The `type` prop selects the keyboard: text, email, password, number. A secure field is `type: password` with a show/hide IconButton in `action`.

## States

default, focused, disabled, readonly (raised background, value selectable, not editable), invalid (thick border, `aria-invalid`; the `error` slot Status carries icon and text). `required` adds an asterisk to the label and `aria-required`; `badge` shows a small tag (e.g. CSPRNG, FIXED) inside the box.

## Behavior

Validation runs on submit, or when the field is left; the error says what to fix. The box is at least 48 high. A secure field hides its value until the action button toggles it; paste and browse actions sit in the same slot.

## Accessibility

The label is always visible and tied to the input. Helper text is the input's description. An error is announced with its icon and text, never by color alone, and the input is marked invalid. The action is a labeled IconButton.

## Layer

Base.

## Adaptation

Fills the width of its container at every size class.

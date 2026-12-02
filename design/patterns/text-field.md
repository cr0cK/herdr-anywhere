---
component: TextField
provenance:
  source: seed
---

# Text Field

## Purpose

A single line of text typed by the person.

## Use when

A short free value is asked: a title, a name, an email, a password.

## Do not use when

The value is one of a few choices (use Chip), or is long text.

## Anatomy

A label above, the input, an optional helper, and an error slot.

## Variants

`format`: single (default), mono (code font, for hosts, paths, ports, keys), area (multi-line mono paste area, for a PEM key).
The `type` prop selects the keyboard: text, email, password, number. A password shows a trailing show/hide control (48px target, eye icon).

## States

default, focused, error, disabled; an error is a Status in its `error` slot, and the field gets a thick bottom border and `aria-invalid`.

## Behavior

Validation runs on submit, or when the field is left; the error says what to fix.

## Accessibility

The label is always visible and tied to the input; an error is announced with its icon and text, never by color alone.

## Layer

Base.

## Adaptation

Fills the width of its container.

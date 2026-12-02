---
component: Status
provenance:
  source: seed
---

# Status

## Purpose

A compact, read-only status carried by an icon and a text label, with a tone that reinforces it.

## Use when

An entity or a field has a state worth naming: agent running, blocked (needs input), idle, error, done; a shell state; a host connected, disconnected, checking or in error; a validation message.

## Do not use when

The message needs actions (use a Banner), is transient (use a Toast), or is an attribute that may be pressed (use a Chip).

## Anatomy

An icon, then a label, on a flat raised surface.

## Variants

None. The `tone` prop takes `neutral` (default), `info`, `success`, `warning`, `error`, `running`, `blocked`, `idle`, the same list as Chip. The tone colors the icon only; the label stays in the surface text color.

## States

default.

## Behavior

None; it is not interactive and has no touch target.

## Accessibility

The icon and the label are required so a status is never shown by color alone. The icon is decorative; the label is the accessible name.

## Layer

Base.

## Adaptation

Same at every size class.

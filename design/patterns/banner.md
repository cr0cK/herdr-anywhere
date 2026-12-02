---
component: Banner
provenance:
  source: seed
---

# Banner

## Purpose

A message that stays in the flow of the page.

## Use when

The page or a section has a state to report with actions: offline, expired, an incident.

## Do not use when

The message is transient (use a Toast), or about one field (use a Status).

## Anatomy

An icon, a label, the actions, and optionally one dismiss control.

## Variants

`info`, `success`, `warning`, `danger`. Flat surface with a 1px border and
icon in the tone color; the text stays readable on-surface. Info uses the
primary tone, never a saturated blue. The tone is never carried by color
alone: the icon and the label are always present.

## States

default.

## Behavior

It stays until the condition ends or it is dismissed. The `onDismiss` prop
adds a single 48px dismiss control; without it there is none. A destructive
action goes in the `actions` slot as a real Button (48px), never a bare link.

## Accessibility

role=status (role=alert for danger); the label and the icon carry the message.

## Layer

Base.

## Adaptation

Its actions wrap under the label when the row is too narrow, at compact first.

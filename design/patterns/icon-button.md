---
component: IconButton
provenance:
  source: seed
---

# Icon Button

## Purpose

An action drawn as an icon alone, where the icon is universal.

## Use when

A toolbar or a row needs a compact, well-known action: search, more, close, back, or a toggle such as a filter.

## Do not use when

The meaning is not obvious from the icon alone (use a Button with a label).

## Anatomy

An icon (24px) inside a 48px touch target, and a label that is its accessible name.

## Variants

kind: ghost (default, no container), outline (thin border), filled (raised surface).

## States

default, pressed, selected, disabled. Selected marks a toggle (aria-pressed) with the selected background.

## Behavior

Never the primary action of a page. The target is 48px even where the icon looks smaller; there is no compact exception.

## Accessibility

The label is required: it is read by assistive technology and shown as a tooltip. A selected button exposes aria-pressed.

## Layer

Base.

## Adaptation

Same at every size class; the touch target never shrinks.

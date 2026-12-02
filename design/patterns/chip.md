---
component: Chip
provenance:
  source: seed
---

# Chip

## Purpose

A compact label: a read-only attribute or status, or a pressable filter or choice.

## Use when

- display: a short tag or a status is shown (key state, agent state), with a tone and an icon.
- action: a few options filter a list or set a value.

## Do not use when

The action is the main one of the page (use a Button). A longer status message belongs to a Banner.

## Anatomy

An optional leading icon and a label. A tone without an explicit icon gets the icon of its name (info, success, warning, error, running, blocked, idle); neutral has none.

## Variants

kind: display (default), action. Display is flat, borderless, never focusable and needs no 48px target. Action is outlined, at least 48px, and pressable.

Props: tone (neutral, info, success, warning, error, running, blocked, idle) tints the icon only; the label and the icon always carry the meaning, never color alone.

## States

default, selected, disabled. Selected and disabled apply to the action kind.

## Behavior

A chip never shrinks or wraps its label, so it keeps one width per label. A selected action chip stays selected until pressed again.

## Accessibility

aria-pressed carries the selected state of an action chip. A display chip is plain text: no button role, no tab stop.

## Layer

Base.

## Adaptation

Chips wrap onto the next line.

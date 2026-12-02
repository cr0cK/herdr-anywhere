---
component: Tag
provenance:
  source: proposed
---

# Tag

## Purpose

A compact read-only label: auth type (TS/KEY/PWD), BLK count, CI ok, PR #42, branch, tool.

## Use when

A short attribute is shown inside a row or card and nothing happens when it is touched.

## Do not use when

The label filters or selects (use Chip). Never carry a status by color alone: put it in the label text.

## Anatomy

A text label with a thin border, and an optional leading icon.

## Variants

None.

## States

default only. It is never pressable, so it has no pressed, focus or disabled state.

## Behavior

Nothing: it is plain text, not a target.

## Accessibility

Plain text read in order. The icon is decorative; the label carries the meaning.

## Layer

Base.

## Adaptation

Tags wrap onto the next line in their container.

---
component: Chip
provenance:
  source: proposed
---

# Chip

## Purpose

A compact label: a read-only tag (auth type TS/KEY/PWD, BLK count, CI ok, PR #42, branch, tool, scope) or a selectable filter.

## Use when

A short attribute is shown (tag), or a few options filter a list (filter).

## Do not use when

The action is the main one of the page (use a Button), or exactly one of several options must be chosen (use Segmented). Never carry a status by color alone: put it in the label text.

## Anatomy

A label, and an optional leading icon. The filter variant adds a thick bottom edge.

## Variants

kind: tag (default, read-only, a span, not a target), filter (a button, 48px target).

## States

default, selected, disabled. Selected is filled and its bottom edge flips, so it does not rely on color alone.

## Behavior

A tag does nothing. A selected filter stays selected until pressed again.

## Accessibility

The filter is a button whose aria-pressed carries the selected state. The tag is plain text.

## Layer

Base.

## Adaptation

Chips wrap onto the next line.

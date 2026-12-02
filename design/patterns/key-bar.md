---
component: KeyBar
provenance:
  source: proposed
---

# KeyBar

## Purpose

The row of keys shown above the keyboard in the full terminal: extra keys the soft keyboard lacks (Esc, Tab, Ctrl, Alt, arrows) or quick replies for an agent that waits (yes, no, approve).

## Use when

- keys: the terminal needs keys a touch keyboard does not offer.
- replies: an agent is blocked on a question with a few known answers.

## Do not use when

The choices are navigation or filters of a page (use Chips or a NavBar). More than a few replies with long text belong to a list.

## Anatomy

A single horizontal row inside a toolbar. Each key is a Chip (kind action) or a Button placed in the keys slot, in reading order.

## Variants

kind: keys (default), replies. Same layout; the kind tells the screen which set of keys it carries.

## States

default. A toggle key (Ctrl, Alt) is a Chip action in its selected state: aria-pressed plus an underlined label on top of the filled color.

## Behavior

Every key is a target of at least 48px and never shrinks or wraps. When the keys exceed the width, the row scrolls horizontally; it never wraps onto a second line. A toggle stays selected until pressed again or until the next key it modifies is sent.

## Accessibility

The row is a toolbar named by the label prop (for example "Terminal keys" or "Quick replies"). Toggles expose aria-pressed; the selected mark is the fill and the underline, not color alone.

## Layer

Base.

## Adaptation

Same on every size class: one scrolling row.

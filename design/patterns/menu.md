---
component: Menu
provenance:
  source: seed
---

# Menu

## Purpose

A short list of actions of one record or control: rename, copy public key, delete; workspace and agent actions.

## Use when

Actions do not all fit in the bar, or belong to one record (a key row, a workspace, an agent).

## Do not use when

- The choices are the destinations of the product (use NavBar).
- The user picks one value among several and the choice stays visible (use Popover).

## Anatomy

A raised panel holding a column of entries. Each entry is a ghost Button (fill width) with an icon and a label, at least 48 high. The destructive entry is a `destructive-outline` Button: danger text and icon, never colour alone, placed last.

## Variants

None.

## States

default.

## Behavior

Pressing an entry runs it and closes the menu. A destructive entry opens a destructive Dialog instead of acting at once. The menu draws no close control: the page supplies the single dismissal (its trigger, or an outside press, or Escape).

## Accessibility

The panel is a labelled group (`label` prop). Entries are native buttons reachable by keyboard; the first takes focus when it opens, focus returns to the trigger on close. Every entry has a visible label next to its icon.

## Layer

`popover`.

## Adaptation

Opens below its control; AppBar overflow fills it at compact.

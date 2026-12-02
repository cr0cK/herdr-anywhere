---
component: Menu
provenance:
  source: seed
---

# Menu

## Purpose

A short list of actions opened from a control.

## Use when

Actions do not all fit in the bar, or belong to one record.

## Do not use when

The choices are the destinations of the product (use NavBar).

## Anatomy

An optional heading, a list of rows (each at least 48 high), and an optional footer of Buttons, drawn over the page. Used for the hosts and agents popovers.

## Variants

None.

## States

default.

## Behavior

Pressing an entry runs it and closes the menu. The selected row is marked by a leading icon, never by color alone. The menu draws no dismissal control: when dismissible, the page provides exactly one (the control that opened it).

## Accessibility

Entries are native actions, reachable by keyboard; the first takes focus when it opens. The heading names the menu.

## Layer

`popover`.

## Adaptation

Opens below its control; AppBar overflow fills it at compact.

---
component: AppBar
provenance:
  source: seed
---

# App Bar

## Purpose

The one flat bar at the top of a page. It carries the page title once; no page repeats it in a card below.

## Use when

A page has a title and at most two actions, with an optional back or menu action.

## Do not use when

The product navigation (use NavBar), or when a header card would repeat the title.

## Anatomy

An optional leading IconButton (48), the title, and up to two trailing IconButtons (48). The title is the `title` prop with an optional `subtitle`, or the `title` slot holding switcher triggers (a label Button with a chevron-down, 48 high, opening a popover) such as the host and agents switchers. The bar is flat with a 1px bottom border and no box.

## Variants

None.

## States

default.

## Behavior

Title and subtitle are cut with an ellipsis. The title slot takes over from the title prop. At compact it keeps one action and moves the others into a Menu.

## Accessibility

The bar is a banner landmark; the page title stays the only h1. Switcher triggers carry an accessible name that says what they switch.

## Layer

Base, or sticky when the layout pins it.

## Adaptation

At compact: `overflow` of the actions into a Menu, keeping 1.

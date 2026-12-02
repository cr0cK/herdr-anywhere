---
component: NavBar
provenance:
  source: proposed
---

# Nav Bar

## Purpose

The primary navigation between the three top-level destinations: Feed, Hosts, Keys.

## Use when

At the root of the app, on every top-level page.

## Do not use when

On a detail or form page, or for more than five destinations.

## Anatomy

A nav landmark with three links. Each link stacks an icon over a text label, 48 px minimum.

## Variants

placement: bottom (a row along the bottom edge), rail (a narrow column along the left edge).

## States

default. The selected destination is set by the `selected` prop: a primary mark on its edge, a tinted background, bold text and aria-current="page". Color is never the only cue.

## Behavior

Each link navigates to its destination (onFeed, onHosts, onKeys). The selected link does not navigate.

## Accessibility

A nav landmark with a label; every item has a visible text label and an icon hidden from assistive technology. The current page is exposed with aria-current. Focus ring on each item.

## Layer

Part of the layout, not an overlay: footer zone at compact, left edge otherwise.

## Adaptation

compact: bottom. medium and expanded: rail. A rail is used at 844x390 landscape because the height is short: three items of 48 px fit in a column and no height is spent on a bar.

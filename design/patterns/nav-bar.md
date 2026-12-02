---
component: NavBar
provenance:
  source: seed
---

# Nav Bar

## Purpose

The primary navigation between the product's top-level destinations.

## Use when

A product has two to five destinations.

## Do not use when

The destinations are many or nested (use a drawer in the layout).

## Anatomy

A row of IconButtons inside a nav landmark.

## Variants

placement: bar (default, a row at the bottom edge) or rail (a column at the leading edge).

## States

default.

## Behavior

Each item navigates to the state of its destination.

## Accessibility

A nav landmark with a label; each item has an accessible name.

## Layer

Sticky, at the bottom edge at compact.

## Adaptation

Bottom bar at compact; at medium and expanded the placement becomes rail. The selected item is an IconButton in the pressed state (border and fill, not color only).

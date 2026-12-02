---
component: AppBar
provenance:
  source: seed
---

# App Bar

## Purpose

The bar at the top of a page.

## Use when

A page has a title and a few actions.

## Do not use when

The product navigation (use NavBar).

## Anatomy

An optional `back` slot (IconButton or Button, every kind), an optional leading IconButton, the title, a `context` slot (Tag, Chip, Status: host, workspace, pane chips), a `badge` (prop or Tag slot, e.g. attention counter), and the actions. The feed kind has no title: the actions slot holds the Hosts and Agents popover triggers (Button or Menu), and the triage slot holds the !N cell (Button or Status) at the far end.

## Variants

- `kind`: `page` (default: back, title, actions), `feed` (popover triggers and the triage cell, no title), `minimal` (title only, for the empty state; no actions). The title is optional so the bar never repeats the layout's page title. Every pressable child keeps a 48 target.

## States

default.

## Behavior

The back slot is an `<a>` (navigate) or a button, never carries aria-pressed, and returns to the parent page. The title may be bound text (host name, key name). The badge (prop `badge` text, or a Tag in the `badge` slot) always shows text, never color alone. No overflow menu: the bar never moves actions into a Menu.

## Accessibility

The bar is a banner landmark; the page title stays the only h1.

## Layer

Base, or sticky when the layout pins it.

## Adaptation

None: the bar is the same at every size class; the context chips wrap.

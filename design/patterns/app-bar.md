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

An optional leading IconButton, the title, and the actions. The feed kind has no title: the actions slot holds the Hosts and Agents popover triggers (Button or Menu), and the triage slot holds the !N cell (Button or Status) at the far end.

## Variants

- `kind`: `page` (default: back, title, actions), `feed` (popover triggers and the triage cell, no title), `minimal` (title only, for the empty state; no actions). The title is optional so the bar never repeats the layout's page title. Every pressable child keeps a 48 target.

## States

default.

## Behavior

At compact it keeps one action and moves the others into a Menu.

## Accessibility

The bar is a banner landmark; the page title stays the only h1.

## Layer

Base, or sticky when the layout pins it.

## Adaptation

At compact: `overflow` of the actions into a Menu, keeping 1.

---
component: Terminal
provenance:
  source: proposed
---

# Terminal

## Purpose

The pane output viewport: monospace lines of agent or shell output, pre-sized in columns.

## Use when

Showing the text of a pane: fullscreen, inline under an agent row, or as a raw grid.

## Do not use when

The text is prose or a log summary (use Text or ListItem). Input and keys are separate controls, not part of Terminal.

## Anatomy

The output block (type role `code`), an optional prompt line, and an optional notice row below.

## Variants

`mode`: `preview` (muted, read-only snapshot), `live` (streaming, primary border), `readable` (wraps long lines), `raw` (exact visible grid, no wrap, background surface).

## States

default; loading (output dimmed, notice optional); error (last output kept, notice row states the failure; retry is a node of the page, e.g. a Banner); closed (output dimmed, notice says the pane is gone).

## Behavior

It draws the `text` prop as given and never edits it. `columns` is the width of the grid in characters; lines beyond the viewport scroll horizontally except in `readable`.

## Accessibility

A labelled region; the output is focusable so it can be scrolled by keyboard. The notice is announced (`alert` on error, `status` otherwise).

## Layer

Base.

## Adaptation

Fills the width of its parent; horizontal scroll replaces any reflow, so the column count holds on every size class.

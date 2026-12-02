---
component: KeyBar
provenance:
  source: proposed
---

# KeyBar

## Purpose

A collapsible grid of key buttons: terminal special keys (Esc, Tab, Ctrl, arrows) or the quick replies of an agent (y/n, 1/2/3).

## Use when

The user must send keys a touch keyboard lacks, or answer an agent prompt with one tap.

## Do not use when

The input is free text (use a TextField), or the action is a page action (use a Button).

## Anatomy

A toggle button (label and a disclosure arrow), and, when expanded, a wrapping grid of key buttons. Every key is at least 48px wide and tall; labels use the code type role; corners are square; gaps are 8.

## Variants

mode: collapsed (toggle only, default), expanded (toggle and keys).

## States

default, disabled.

## Behavior

The toggle shows or hides the keys. A key press sends that key and leaves the grid open. The keys prop is a comma-separated list; each entry is `key`, `key:Label` or `key:Label:tone`, tone being `positive`, `destructive` or `neutral` (default; an unknown tone is neutral, an entry without a key is dropped). Example: `y:Allow:positive,n:Deny:destructive,1:Yes,2:Abort,Enter,Esc,^C:Stop:destructive`. Labels cannot contain `,` or `:`. The key is set in the code type, the label in caption. A positive key carries a check icon and a destructive key a stop icon, so tone is never carried by colour alone.

## Accessibility

The toggle carries aria-expanded. The grid is a labelled group. Focus is visible on every key.

## Layer

Base.

## Adaptation

Keys wrap onto the next row; no size class changes the layout.

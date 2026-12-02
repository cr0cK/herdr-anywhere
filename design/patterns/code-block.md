---
component: CodeBlock
provenance:
  source: proposed
---

# Code Block

## Purpose

Read-only monospace text on several lines, with an optional copy action.

## Use when

A value must be read exactly or copied: a public key, a fingerprint, a host key to trust (first connection), diagnostic log lines, an import-error excerpt.

## Do not use when

The text is editable (use a field), or is ordinary prose or a single short value (use Text or a ListItem).

## Anatomy

An optional label above; a raised, bordered block holding the text in the code role; an optional copy IconButton (48px) at the end of the block.

## Variants

None.

## States

default.

## Behavior

Long values wrap at any character; nothing is truncated or scrolled sideways. Line breaks in the value are kept. Copy puts the whole value on the clipboard.

## Accessibility

The text block is focusable so it can be reached and selected by keyboard. The copy button is named "Copy" plus the label when there is one.

## Layer

Base.

## Adaptation

Same at every size class; it fills the width of its container.

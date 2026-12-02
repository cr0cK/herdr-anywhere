---
component: KeyValue
provenance:
  source: proposed
---

# Key Value

## Purpose

A labelled read-only value on a detail screen.

## Use when

Facts about one record are shown: host diagnostics (transport, port, latency, version), key detail (fingerprint, public key, created).

## Do not use when

The row opens something (use ListItem) or the value is editable (use TextField).

## Anatomy

A muted label above its value, and an optional trailing copy action.

## Variants

value: text (default) or mono, which sets the value in the code type role for fingerprints and keys.

## States

default.

## Behavior

Long values wrap onto several lines and are never truncated. The action slot takes one IconButton (48px) that copies the value.

## Accessibility

Label and value are a description list term and detail. The copy IconButton carries its own accessible name, such as "Copy fingerprint".

## Layer

Base.

## Adaptation

Same layout at every size class; the value wraps to the available width.

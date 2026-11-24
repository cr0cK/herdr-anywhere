# Security policy

## Supported versions

Only the latest release receives fixes.

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub:
<https://github.com/cr0cK/herdr-anywhere/security/advisories/new>. Do not open a public issue.

Include the app version, the device and OS version, the Herdr server version, the steps to
reproduce, and the impact you observed. You can expect an acknowledgement within a week.

## Scope

In scope: anything in this repository that could bypass SSH host-key verification (TOFU), leak
stored private keys or credentials from secure storage, execute unintended commands over SSH,
malform Protocol 22 NDJSON framing/parsing, or expose sensitive data in diagnostics or logs.
Vulnerabilities in Flutter, `dartssh2`, or the Herdr server itself belong to their upstream
projects.

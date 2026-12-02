# studio-nav-model design

## Intent

herdr-anywhere is a phone-first Flutter client (landscape and tablet too) to reach SSH hosts and
drive coding agents and shells running in tmux-like panes. It holds hosts, SSH keys, a feed of
agents and shells grouped by workspace, and a full-screen terminal per pane. This model rebuilds
the hand-drawn NAV mockup (57 states) as one consistent design: at most 7 type roles, every
spacing on the scale, 48 px touch targets, entities drawn only through their views, status never
by color alone, one dismissal control per dismissible overlay. Tokens and component contracts come
from the existing Flutter design system (`app/lib/src/design_system`), with the mockup's palette
where the Dart theme differs.

## Decisions

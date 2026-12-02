# studio-nav-model design

## Intent

Rebuild the NAV mockup of herdr-anywhere (a phone-first Flutter client to reach SSH hosts and drive coding agents and shells in tmux-like panes) as one consistent design model. The mockup has 57 states drawn by hand, with dozens of type styles and off-scale spacing. The model keeps its content and actions but holds to at most 7 type roles and the spacing scale. It draws each entity (host, key, agent, shell, workspace, pane) only through its views. A status is never shown by color alone. Each dismissible overlay has one dismissal control, and a non-dismissible one has none. Every control is at least 48 px. Tokens and component contracts come from the existing Flutter design system, with the mockup's palette. Viewports: phone, landscape 844x390, tablet 1024x768. Locale en. Fonts: Inter and JetBrains Mono.

## Decisions

- **D1** (2026-12-02) (proposed) Palette: the mockup's dark and light colors replace the Dart theme's (teal accent, new background/surface/foreground/muted/danger/warn/ok). Border is lightened (dark `#5b7391`, light `#748399`) from the mockup's `--border-strong` to pass 3:1 non-text contrast. [token:color]
- **D2** (2026-12-02) (proposed) Type: 27 extracted styles collapse to 7 roles: display 18/700, title 16/700, heading 14/600, body 13/400, label 12.5/600, caption 11.5/400 (Inter), code 11/400 (JetBrains Mono). Tracked uppercase micro-labels fold into caption or code. [token:type]
- **D3** (2026-12-02) (proposed) Spacing scale is 0, 4, 8, 12, 16, 24, 32, 48. Off-grid values snap: 1,2,3,5 to 4; 6 to 8; 10 to 12; 14,18 to 16. [token:space]
- **D4** (2026-12-02) (proposed) Controls are 48 px minimum (`size.control.md`); rows of host, key and triage lists are `size.control.lg` 56. The mockup's 24, 28, 32 and 40 px controls grow to 48. [token:size]
- **D5** (2026-12-02) (proposed) Radii are small (sm 2, md 4, lg 6) and shadows near flat (md and lg for overlays only); the app and mockup are square and flat, so a source value does not exist. [token:radius] [token:elevation]
- **D6** (2026-12-02) (proposed) Sample page is `keys`: it fixes the direction (flat, bordered surfaces, teal accent). [page:keys]
- **D7** (2026-12-02) (proposed) Status is shown by an entity view Chip with a text label bound to the enum, plus an icon at kit step, never by color alone. [entity:agent] [entity:shell] [entity:key] [entity:host]

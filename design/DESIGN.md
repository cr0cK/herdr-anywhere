# studio-nav-model design

## Intent

Rebuild the NAV mockup of herdr-anywhere (a phone-first Flutter client to reach SSH hosts and drive coding agents and shells in tmux-like panes) as one consistent design model. The mockup has 57 states drawn by hand, with dozens of type styles and off-scale spacing. The model keeps its content and actions but holds to at most 7 type roles and the spacing scale. It draws each entity (host, key, agent, shell, workspace, pane) only through its views. A status is never shown by color alone. Each dismissible overlay has one dismissal control, and a non-dismissible one has none. Every control is at least 48 px. Tokens and component contracts come from the existing Flutter design system, with the mockup's palette. Viewports: phone, landscape 844x390, tablet 1024x768. Locale en. Fonts: Inter and JetBrains Mono.

## Decisions

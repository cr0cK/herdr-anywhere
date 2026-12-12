// The project's mockup kit: the tokens and components every spec mockup under docs/specs/mockups/ is
// built from. Target: Flutter. Each component stands for one real widget of app/lib/ (see `source`),
// and draws only what that widget renders. Tokens mirror HerdrThemeTokens / HerdrSpacing /
// HerdrTypography in app/lib/src/design_system/herdr_theme.dart.
//
// Conventions of this kit:
//   density="portrait|landscape"  the widget's `compact` / isHerdrLandscape(context) branch
//                                 (portrait also stands for tablet: width >= 600 && height < 500 is landscape)
//   viewport="portrait|landscape|tablet"  the MediaQuery size read by overlays (x-device frames it)
//   enabled="false"               onPressed == null
//   slot="..."                    a widget parameter that takes a widget (chips, actions, trailing...)
// Flutter layout widgets (x-column, x-row, x-expanded, x-gap, x-text...) carry the layout between them.
(() => {
  // ---- helpers (build css strings from tokens only) -------------------------------------------
  const v = (n) => `var(--${n})`;
  const SP = ['2', '4', '6', '8', '10', '12', '14', '16', '20'];
  const TONE_LIST = ['neutral', 'ok', 'warn', 'danger', 'accent'];
  // HerdrThemeTokens.tonePalette: tone -> [foreground, background, border]
  const TONES = {
    ok: ['ok', 'ok-bg', 'ok'], warn: ['warn', 'warn-bg', 'warn'], danger: ['danger', 'danger-bg', 'danger'],
    accent: ['accent', 'acc-bg', 'accent'], neutral: ['muted', 'neutral-bg', 'border'],
  };
  const sub = (s, t) => s.replace(/@fg/g, v('color-' + TONES[t][0])).replace(/@bg/g, v('color-' + TONES[t][1])).replace(/@bd/g, v('color-' + TONES[t][2]));
  // one rule per tone: toneRules('tone', ' .dot', 'background: @fg;')
  const toneRules = (attr, inner, decl) => TONE_LIST.map((t) => `:host([${attr}="${t}"])${inner} { ${sub(decl, t)} }`).join('\n');
  // font shorthand from a text token + ligatures off (the app disables liga/calt on every mono style)
  const F = (n) => `font: var(--text-${n}); font-variant-ligatures: none;`;
  const ELL = 'overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0;';
  const RESET = ':host, *, *::before, *::after { box-sizing: border-box; }\n';
  const dens = (attr) => ({ density: ['portrait', 'landscape'] });
  const spaceRules = (sel, prop) => SP.map((n) => `${sel.replace('@', n)} { ${prop}: ${v('space-' + n)}; }`).join('\n');
  const mk = (def) => Object.assign({}, def, { css: RESET + def.css });
  const D = 'app/lib/src/design_system/';
  const N = 'app/lib/src/navigation/';

  const tokens = {
    // Always-dark terminal palette (TRM.md 3.1, HerdrAnsiPalette).
    'color-ansi-bg': '#090D12', 'color-ansi-fg': '#E6EDF3', 'color-ansi-muted': '#9FB0C3', 'color-ansi-link': '#14B8A6', 'color-ansi-sel': '#14B8A620',
    'color-ansi-pal-0': '#475569', 'color-ansi-pal-1': '#f87171', 'color-ansi-pal-2': '#4ade80', 'color-ansi-pal-3': '#fbbf24',
    'color-ansi-pal-4': '#60a5fa', 'color-ansi-pal-5': '#c084fc', 'color-ansi-pal-6': '#2dd4bf', 'color-ansi-pal-7': '#cbd5e1',
    'color-ansi-pal-8': '#94a3b8', 'color-ansi-pal-9': '#fca5a5', 'color-ansi-pal-10': '#86efac', 'color-ansi-pal-11': '#fde047',
    'color-ansi-pal-12': '#93c5fd', 'color-ansi-pal-13': '#d8b4fe', 'color-ansi-pal-14': '#5eead4', 'color-ansi-pal-15': '#f8fafc',
    // spacing: HerdrSpacing + the odd values the widgets hardcode (chip padding 5, dot gap 5, cell padding 9, ...)
    'space-2': '2px', 'space-3': '3px', 'space-4': '4px', 'space-5': '5px', 'space-6': '6px', 'space-7': '7px', 'space-8': '8px',
    'space-9': '9px', 'space-10': '10px', 'space-12': '12px', 'space-14': '14px', 'space-16': '16px', 'space-20': '20px',
    // radii: HerdrThemeTokens.radius* (all 0: the CLI look is square)
    'radius-card': '0px', 'radius-banner': '0px', 'radius-control': '0px', 'radius-control-compact': '0px', 'radius-modal': '0px', 'radius-pill': '0px',
    // borders (1px is the literal hairline): accent rules and rails
    'border-width-accent': '2px', 'border-width-rail': '3px', 'border-width-focus': '1.5px',
    // fonts: bundled Inter + JetBrains Mono (HerdrTypography)
    'font-ui': "'Inter', system-ui, sans-serif",
    'font-mono': "'JetBrains Mono', ui-monospace, monospace",
    'font-size-9-5': '9.5px', 'font-size-10': '10px', 'font-size-10-5': '10.5px', 'font-size-11': '11px', 'font-size-11-5': '11.5px',
    'font-size-12': '12px', 'font-size-12-5': '12.5px', 'font-size-13': '13px', 'font-size-14': '14px', 'font-size-15': '15px', 'font-size-16': '16px',
    'font-weight-regular': '400', 'font-weight-medium': '500', 'font-weight-semibold': '600', 'font-weight-bold': '700',
    'ls-chip-label': '0.38px', 'ls-pill': '0.4px', 'ls-header-sheet': '0.42px', 'ls-cue': '0.44px', 'ls-tag': '0.6px',
    'ls-header-section': '0.63px', 'ls-form-kicker': '0.8px',
    // text styles: the TextStyles the widgets build (weight size/line-height family); Flutter `height` = line-height
    'text-body': 'var(--font-weight-regular) var(--font-size-14)/1.4286 var(--font-ui)',
    'text-body-sm': 'var(--font-weight-regular) var(--font-size-13)/1.45 var(--font-ui)',
    'text-caption': 'var(--font-weight-regular) var(--font-size-12)/1.2 var(--font-ui)',
    'text-mono-body': 'var(--font-weight-regular) var(--font-size-12)/1.45 var(--font-mono)',
    'text-mono-strong': 'var(--font-weight-bold) var(--font-size-12)/1.45 var(--font-mono)',
    'text-mono-label': 'var(--font-weight-semibold) var(--font-size-11)/1.2 var(--font-mono)',
    'text-mono-title': 'var(--font-weight-bold) var(--font-size-15)/1.25 var(--font-mono)',
    'text-chip-label': 'var(--font-weight-bold) var(--font-size-9-5)/1.8947 var(--font-mono)',
    'text-chip-value': 'var(--font-weight-medium) var(--font-size-11)/1.6364 var(--font-mono)',
    'text-button': 'var(--font-weight-semibold) var(--font-size-12-5)/1.15 var(--font-mono)',
    'text-button-compact': 'var(--font-weight-semibold) var(--font-size-11)/1.15 var(--font-mono)',
    'text-button-disabled': 'var(--font-weight-semibold) var(--font-size-12)/1.15 var(--font-mono)',
    'text-cell': 'var(--font-weight-semibold) var(--font-size-11)/1 var(--font-mono)',
    'text-section-title': 'var(--font-weight-bold) var(--font-size-11)/1 var(--font-mono)',
    'text-subtitle': 'var(--font-weight-regular) var(--font-size-11)/1 var(--font-ui)',
    'text-chevron-sm': 'var(--font-weight-bold) var(--font-size-12)/1 var(--font-mono)',
    'text-chevron': 'var(--font-weight-bold) var(--font-size-13)/1 var(--font-mono)',
    'text-header-section': 'var(--font-weight-bold) var(--font-size-10-5)/1.1 var(--font-mono)',
    'text-header-sheet': 'var(--font-weight-bold) var(--font-size-11-5)/1.1 var(--font-mono)',
    'text-close': 'var(--font-weight-medium) var(--font-size-16)/1 var(--font-mono)',
    'text-ws-title': 'var(--font-weight-bold) var(--font-size-11-5)/1.5652 var(--font-mono)',
    'text-ws-context': 'var(--font-weight-regular) var(--font-size-10-5)/1.7143 var(--font-mono)',
    'text-row-title': 'var(--font-weight-semibold) var(--font-size-12-5)/1.44 var(--font-ui)',
    'text-row-subtitle': 'var(--font-weight-regular) var(--font-size-11-5)/1.25 var(--font-ui)',
    'text-row-meta': 'var(--font-weight-regular) var(--font-size-11)/1.25 var(--font-mono)',
    'text-pill': 'var(--font-weight-bold) var(--font-size-10)/1.2 var(--font-mono)',
    'text-cue': 'var(--font-weight-bold) var(--font-size-11)/1 var(--font-mono)',
    'text-banner-title': 'var(--font-weight-bold) var(--font-size-11-5)/1.25 var(--font-mono)',
    'text-banner-message': 'var(--font-weight-regular) var(--font-size-12)/1.35 var(--font-ui)',
    'text-telemetry': 'var(--font-weight-regular) var(--font-size-11)/1.1 var(--font-mono)',
    'text-telemetry-compact': 'var(--font-weight-regular) var(--font-size-10-5)/1.1 var(--font-mono)',
    'text-peek': 'var(--font-weight-semibold) var(--font-size-11)/1 var(--font-mono)',
    'text-appbar-title': 'var(--font-weight-bold) var(--font-size-15)/1.2 var(--font-mono)',
    'text-appbar-subtitle': 'var(--font-weight-regular) var(--font-size-11)/1.2 var(--font-mono)',
    'text-field-tag': 'var(--font-weight-semibold) var(--font-size-9-5)/1 var(--font-mono)',
    'text-field-input': 'var(--font-weight-regular) var(--font-size-12-5)/1.3 var(--font-mono)',
    'text-field-error': 'var(--font-weight-medium) var(--font-size-11-5)/1.2 var(--font-ui)',
    'text-kv-label': 'var(--font-weight-regular) var(--font-size-11)/1.35 var(--font-mono)',
    'text-kv-value-mono': 'var(--font-weight-medium) var(--font-size-11-5)/1.3 var(--font-mono)',
    'text-kv-value-ui': 'var(--font-weight-medium) var(--font-size-12)/1.3 var(--font-ui)',
    'text-switch-title': 'var(--font-weight-semibold) var(--font-size-11-5)/1.2 var(--font-mono)',
    'text-switch-subtitle': 'var(--font-weight-regular) var(--font-size-11-5)/1.2 var(--font-ui)',
    'text-switch-state': 'var(--font-weight-bold) var(--font-size-10)/1 var(--font-mono)',
    'text-form-kicker': 'var(--font-weight-bold) var(--font-size-10)/1.2 var(--font-mono)',
    'text-swipe': 'var(--font-weight-regular) var(--font-size-10-5)/1 var(--font-mono)',
    'text-swipe-strong': 'var(--font-weight-semibold) var(--font-size-10-5)/1 var(--font-mono)',
    'text-swipe-arrow': 'var(--font-weight-semibold) var(--font-size-14)/1 var(--font-mono)',
    'text-swap-candidate': 'var(--font-weight-semibold) var(--font-size-11)/1 var(--font-mono)',
    'text-acc-name': 'var(--font-weight-semibold) var(--font-size-12-5)/1.2 var(--font-ui)',
    'text-acc-expand': 'var(--font-weight-bold) var(--font-size-15)/1 var(--font-mono)',
    // component sizes (dp). Tier 1 chrome 40/32, tier 2 bars 32/26, workspace header 36/32, tier 3 rows 48/44
    'h-tier1-portrait': '40px', 'h-tier1-landscape': '32px',
    'h-tier2-portrait': '32px', 'h-tier2-landscape': '26px',
    'h-workspace-header-portrait': '36px', 'h-workspace-header-landscape': '32px',
    'h-row-portrait': '48px', 'h-row-landscape': '44px',
    'h-select': '48px', 'h-switch-portrait': '48px', 'h-switch-landscape': '40px',
    'h-inline-cli': '36px', 'h-inline-row-portrait': '32px', 'h-inline-row-landscape': '28px',
    'h-bar-control-portrait': '28px', 'h-bar-control-landscape': '24px',
    'h-icon-button': '48px', 'h-chip': '18px', 'h-swap-candidate': '22px', 'h-switch-track': '24px',
    'h-text-field-multi': '85px', // derived: minLines 4 x (12.5 x 1.3) + 2 x 10 padding
    'w-touch-min': '48px', 'w-inline-cli': '44px', 'w-icon-control': '28px', 'w-topbar-cell-min': '40px',
    'w-chevron': '14px', 'w-swipe-arrow': '48px', 'w-kv-label': '112px', 'w-kv-label-compact': '84px', 'w-host-path-max': '76px', 'w-chip-max': '128px',
    'w-switch-track': '64px', 'w-expand-button': '32px',
    'size-status-dot': '6px', 'size-agent-icon': '14px', 'size-switch-thumb': '18px',
    'w-modal-max': '420px', 'w-sheet-max': '620px', 'w-top-sheet-start': '420px', 'w-top-sheet-center': '560px', 'w-top-sheet-end': '440px',
    'w-footer-content-max': '532px',
    'sheet-max-height-portrait': '85%', 'sheet-max-height-landscape': '92%', 'top-sheet-max-height-portrait': '92%',
    // viewport sizes of the device frames (NAV.md 4.2 / 4.3, resolveFeedLayoutMode)
    'viewport-portrait-w': '390px', 'viewport-portrait-h': '780px',
    'viewport-landscape-w': '844px', 'viewport-landscape-h': '390px',
    'viewport-tablet-w': '1024px', 'viewport-tablet-h': '768px',
    // modal barriers: showDialog / showModalBottomSheet (black54) and HerdrTopSheet (0x8C000000)
    'color-scrim': '#0000008A', 'color-scrim-top': '#0000008C',
  };

  const themes = {
    dark: {
      'color-bg': '#090D12', 'color-surface': '#0F151D', 'color-surface-elevated': '#161F2B', 'color-fg': '#E6EDF3',
      'color-muted': '#9FB0C3', 'color-border': '#243040', 'color-border-strong': '#3A4F66',
      'color-accent': '#14B8A6', 'color-accent-fg': '#042F2E', 'color-acc-bg': '#14B8A61C',
      'color-ok': '#22C55E', 'color-ok-bg': '#22C55E1C', 'color-warn': '#F59E0B', 'color-warn-bg': '#F59E0B1C',
      'color-danger': '#F87171', 'color-danger-fg': '#140505', 'color-danger-bg': '#F052521F',
      'color-neutral-bg': '#64748B20', 'color-sel-bg': '#14B8A620',
      // derived: Color.alphaBlend(selBg, surface) = HerdrThemeTokens.selectedRowSurface; alphaBlend(accBg, surfaceElevated)
      'color-selected-row': '#10292E', 'color-acc-on-elevated': '#163039',
    },
    light: {
      'color-bg': '#F2F4F7', 'color-surface': '#FFFFFF', 'color-surface-elevated': '#F6F8FA', 'color-fg': '#111827',
      'color-muted': '#4B5563', 'color-border': '#CBD5E1', 'color-border-strong': '#94A3B8',
      'color-accent': '#115E59', 'color-accent-fg': '#FFFFFF', 'color-acc-bg': '#0F766E16',
      'color-ok': '#14532D', 'color-ok-bg': '#16A34A18', 'color-warn': '#92400E', 'color-warn-bg': '#D9770618',
      'color-danger': '#B91C1C', 'color-danger-fg': '#FFFFFF', 'color-danger-bg': '#DC262618',
      'color-neutral-bg': '#64748B18', 'color-sel-bg': '#0F766E16',
      'color-selected-row': '#EAF3F2', 'color-acc-on-elevated': '#E2EDEE',
    },
  };

  const DENS = { density: ['portrait', 'landscape'] };
  const TONE_ATTR = { tone: TONE_LIST };
  const BOOL = (a, b) => [a, b];

  const components = {
    // ======================= Flutter layout =================================================
    'x-device': mk({
      name: 'Device', source: N + 'feed_presentation.dart#resolveFeedLayoutMode',
      summary: 'The screen a mockup shows: a MediaQuery size (portrait 390x780, landscape 844x390, tablet 1024x768)',
      attrs: { viewport: ['portrait', 'landscape', 'tablet'] },
      sample: '<x-herdr-scaffold><x-text>Screen</x-text></x-herdr-scaffold>',
      html: '<slot></slot>',
      css: `:host { display: flex; flex-direction: column; position: relative; overflow: hidden; max-width: 100%;
          background: var(--color-bg); color: var(--color-fg); border: 1px solid var(--color-border);
          width: var(--viewport-portrait-w); height: var(--viewport-portrait-h); ${F('body')} }
        :host([viewport="landscape"]) { width: var(--viewport-landscape-w); height: var(--viewport-landscape-h); }
        :host([viewport="tablet"]) { width: var(--viewport-tablet-w); height: var(--viewport-tablet-h); }
        ::slotted(x-herdr-modal-dialog), ::slotted(x-herdr-bottom-sheet) { position: absolute; top: 0; right: 0; bottom: 0; left: 0; }
        ::slotted(x-herdr-top-sheet) { position: absolute; top: var(--h-tier1-portrait); right: 0; bottom: 0; left: 0; }
        :host([viewport="landscape"]) ::slotted(x-herdr-top-sheet) { top: var(--h-tier1-landscape); }`,
    }),
    'x-column': mk({
      name: 'Column', source: 'flutter:Column', summary: 'Children top to bottom (mainAxisAlignment, crossAxisAlignment, gaps)',
      attrs: { cross: ['center', 'start', 'end', 'stretch'], main: ['start', 'center', 'end', 'space-between'], gap: ['0', ...SP] },
      sample: '<x-text>One</x-text><x-text>Two</x-text>',
      html: '<slot></slot>',
      css: `:host { display: flex; flex-direction: column; min-width: 0; align-items: center; justify-content: flex-start; }
        :host([cross="start"]) { align-items: flex-start; } :host([cross="end"]) { align-items: flex-end; } :host([cross="stretch"]) { align-items: stretch; }
        :host([main="center"]) { justify-content: center; } :host([main="end"]) { justify-content: flex-end; } :host([main="space-between"]) { justify-content: space-between; }
        ${spaceRules(':host([gap="@"])', 'gap')}`,
    }),
    'x-row': mk({
      name: 'Row', source: 'flutter:Row', summary: 'Children left to right (mainAxisAlignment, crossAxisAlignment, gaps)',
      attrs: { cross: ['center', 'start', 'end', 'stretch'], main: ['start', 'center', 'end', 'space-between'], gap: ['0', ...SP] },
      sample: '<x-text>One</x-text><x-text>Two</x-text>',
      html: '<slot></slot>',
      css: `:host { display: flex; flex-direction: row; min-width: 0; align-items: center; justify-content: flex-start; }
        :host([cross="start"]) { align-items: flex-start; } :host([cross="end"]) { align-items: flex-end; } :host([cross="stretch"]) { align-items: stretch; }
        :host([main="center"]) { justify-content: center; } :host([main="end"]) { justify-content: flex-end; } :host([main="space-between"]) { justify-content: space-between; }
        ${spaceRules(':host([gap="@"])', 'gap')}`,
    }),
    'x-wrap': mk({
      name: 'Wrap', source: 'flutter:Wrap', summary: 'Children that wrap onto several lines (spacing = runSpacing)',
      attrs: { gap: ['8', ...SP.filter((n) => n !== '8')] },
      sample: '<x-text>One</x-text><x-text>Two</x-text>',
      html: '<slot></slot>',
      css: `:host { display: flex; flex-wrap: wrap; }
        ${spaceRules(':host([gap="@"])', 'gap')}`,
    }),
    'x-expanded': mk({
      name: 'Expanded', source: 'flutter:Expanded', summary: 'Takes the free space of its Row or Column (flex 1..3)',
      attrs: { flex: ['1', '2', '3'] },
      sample: '<x-text>Fills</x-text>',
      html: '<slot></slot>',
      css: `:host { display: flex; flex-direction: column; flex: 1 1 0; min-width: 0; min-height: 0; }
        :host([flex="2"]) { flex-grow: 2; } :host([flex="3"]) { flex-grow: 3; }
        ::slotted(*) { flex: 1 1 auto; min-height: 0; }`,
    }),
    'x-gap': mk({
      name: 'SizedBox', source: 'flutter:SizedBox', summary: 'A fixed gap between siblings (HerdrSpacing)',
      attrs: { size: ['8', ...SP.filter((n) => n !== '8')] },
      html: '',
      css: `:host { flex: none; }
        ${spaceRules(':host([size="@"])', 'width')}
        ${SP.map((n) => `:host([size="${n}"]) { height: ${v('space-' + n)}; }`).join('\n')}`,
    }),
    'x-spacer': mk({
      name: 'Spacer', source: 'flutter:Spacer', summary: 'Pushes its siblings apart',
      html: '', css: ':host { flex: 1 1 0; }',
    }),
    'x-padding': mk({
      name: 'Padding', source: 'flutter:Padding', summary: 'EdgeInsets around its child (all, or horizontal / vertical / one side)',
      attrs: { all: ['none', ...SP], x: ['none', ...SP], y: ['none', ...SP], top: ['none', ...SP], bottom: ['none', ...SP] },
      sample: '<x-text>Padded</x-text>',
      html: '<slot></slot>',
      css: `:host { display: block; min-width: 0; }
        ${spaceRules(':host([all="@"])', 'padding')}
        ${SP.map((n) => `:host([x="${n}"]) { padding-left: ${v('space-' + n)}; padding-right: ${v('space-' + n)}; }`).join('\n')}
        ${SP.map((n) => `:host([y="${n}"]) { padding-top: ${v('space-' + n)}; padding-bottom: ${v('space-' + n)}; }`).join('\n')}
        ${spaceRules(':host([top="@"])', 'padding-top')}
        ${spaceRules(':host([bottom="@"])', 'padding-bottom')}`,
    }),
    'x-container': mk({
      name: 'Container', source: 'flutter:Container', summary: 'A box with a theme color, padding and hairline borders (decoration)',
      attrs: { color: ['none', 'bg', 'surface', 'surface-elevated'], padding: ['none', ...SP], 'border-top': ['none', 'border', 'border-strong'], 'border-bottom': ['none', 'border', 'border-strong'], align: ['start', 'center'] },
      sample: '<x-text>Content</x-text>',
      html: '<slot></slot>',
      css: `:host { display: block; min-width: 0; }
        ${['bg', 'surface', 'surface-elevated'].map((c) => `:host([color="${c}"]) { background: ${v('color-' + c)}; }`).join('\n')}
        ${spaceRules(':host([padding="@"])', 'padding')}
        :host([border-top="border"]) { border-top: 1px solid var(--color-border); } :host([border-top="border-strong"]) { border-top: 1px solid var(--color-border-strong); }
        :host([border-bottom="border"]) { border-bottom: 1px solid var(--color-border); } :host([border-bottom="border-strong"]) { border-bottom: 1px solid var(--color-border-strong); }
        :host([align="center"]) { display: flex; align-items: center; justify-content: center; text-align: center; }`,
    }),
    'x-scroll': mk({
      name: 'SingleChildScrollView', source: 'flutter:SingleChildScrollView', summary: 'Scrolls its content (scrollbars are hidden, HerdrScrollBehavior)',
      attrs: { axis: ['vertical', 'horizontal'] },
      sample: '<x-text>Scrollable</x-text>',
      html: '<slot></slot>',
      css: `:host { display: block; overflow-y: auto; overflow-x: hidden; min-height: 0; min-width: 0; scrollbar-width: none; }
        :host([axis="horizontal"]) { overflow-x: auto; overflow-y: hidden; }`,
    }),
    'x-divider': mk({
      name: 'Divider', source: 'flutter:Divider', summary: 'A 1px rule in theme border (dividerTheme)',
      html: '', css: ':host { display: block; flex: none; height: 1px; background: var(--color-border); }',
    }),
    'x-text': mk({
      name: 'Text', source: 'flutter:Text',
      summary: 'Text in one of the TextStyles the screens use; "inherit" and "highlight" continue the surrounding DefaultTextStyle (Text.rich spans)',
      attrs: {
        variant: ['body', 'body-muted', 'caption', 'mono', 'mono-muted', 'mono-accent', 'mono-strong', 'label', 'title', 'error', 'inherit', 'highlight'],
        lines: ['wrap', '1'],
      },
      sample: 'The quick brown fox',
      html: '<slot></slot>',
      css: `:host { display: inline; ${F('body')} color: var(--color-fg); }
        :host([variant="body-muted"]) { ${F('body-sm')} color: var(--color-muted); }
        :host([variant="caption"]) { ${F('caption')} color: var(--color-muted); }
        :host([variant="mono"]) { ${F('mono-body')} }
        :host([variant="mono-muted"]) { ${F('mono-body')} color: var(--color-muted); }
        :host([variant="mono-accent"]) { ${F('mono-body')} color: var(--color-accent); }
        :host([variant="mono-strong"]) { ${F('mono-strong')} }
        :host([variant="label"]) { ${F('mono-label')} color: var(--color-muted); }
        :host([variant="title"]) { ${F('mono-title')} }
        :host([variant="error"]) { ${F('field-error')} color: var(--color-danger); }
        :host([variant="inherit"]) { font: inherit; font-variant-ligatures: inherit; color: inherit; }
        :host([variant="highlight"]) { font: inherit; font-variant-ligatures: inherit; font-weight: var(--font-weight-semibold); color: var(--color-fg); }
        :host([lines="1"]) { display: block; ${ELL} }`,
    }),

    // ======================= design_system: theme / feedback ================================
    'x-herdr-chip': mk({
      name: 'HerdrChip', source: D + 'herdr_feedback.dart#HerdrChip',
      summary: 'Borderless two-tone KEY value chip, 18dp high',
      attrs: TONE_ATTR, props: ['label', 'value'], sample: '',
      html: '<span class="k">{{label}}</span><span class="v">{{value}}</span>',
      css: `:host { display: inline-flex; align-items: center; height: var(--h-chip); max-width: var(--w-chip-max); min-width: 0;
          padding: 0 var(--space-5); vertical-align: middle; }
        .k { ${F('chip-label')} letter-spacing: var(--ls-chip-label); text-transform: uppercase; ${ELL} flex: 0 1 auto; }
        .v { ${F('chip-value')} color: var(--color-fg); margin-left: var(--space-4); ${ELL} flex: 0 1 auto; }
        .v:empty { display: none; }
        ${toneRules('tone', '', 'background: @bg;')}
        ${toneRules('tone', ' .k', 'color: @fg;')}`,
    }),
    'x-herdr-status-pill': mk({
      name: 'HerdrStatusPill', source: D + 'herdr_feedback.dart#HerdrStatusPill',
      summary: 'Semantic status chip with an optional leading square dot',
      attrs: { ...TONE_ATTR, dot: BOOL('false', 'true') }, props: ['label'], sample: '',
      html: '<span class="d"></span><span class="t">{{label}}</span>',
      css: `:host { display: inline-flex; align-items: center; padding: var(--space-2) var(--space-6); border: 1px solid var(--color-border); border-radius: var(--radius-pill); min-width: 0; }
        .d { display: none; flex: none; width: var(--size-status-dot); height: var(--size-status-dot); margin-right: var(--space-5); }
        :host([dot="true"]) .d { display: block; }
        .t { ${F('pill')} letter-spacing: var(--ls-pill); min-width: 0; }
        ${toneRules('tone', '', 'background: @bg; border-color: @bd;')}
        ${toneRules('tone', ' .d', 'background: @fg;')}
        ${toneRules('tone', ' .t', 'color: @fg;')}`,
    }),
    'x-herdr-action-cue': mk({
      name: 'HerdrActionCue', source: D + 'herdr_feedback.dart#HerdrActionCue',
      summary: 'Borderless mono action cue (DETAILS >, RETRY >) inside banners and recovery rows',
      attrs: { accent: BOOL('false', 'true') }, props: ['label'], sample: '',
      html: '{{label}}',
      css: `:host { display: block; ${F('cue')} letter-spacing: var(--ls-cue); color: var(--color-fg); ${ELL} }
        :host([accent="true"]) { color: var(--color-accent); }`,
    }),
    'x-herdr-banner': mk({
      name: 'HerdrBanner', source: D + 'herdr_feedback.dart#HerdrBanner',
      summary: 'CLI notice banner: 3px tone left rule, 1px bottom rule, title, message, body, actions, trailing',
      attrs: TONE_ATTR, props: ['title', 'message'],
      sample: '<x-herdr-action-cue slot="trailing" accent="true" label="DETAILS >"></x-herdr-action-cue>',
      html: `<div class="in"><div class="main"><div class="ti">{{title}}</div><div class="msg">{{message}}</div>
          <slot name="body"></slot><div class="actions"><slot name="actions"></slot></div></div><slot name="trailing"></slot></div>`,
      css: `:host { display: block; border-left: var(--border-width-rail) solid var(--color-border); border-bottom: 1px solid var(--color-border); border-radius: var(--radius-banner); }
        .in { display: flex; align-items: center; padding: var(--space-8) var(--space-10); }
        .main { flex: 1 1 0; min-width: 0; display: flex; flex-direction: column; }
        .ti { ${F('banner-title')} }
        .msg { ${F('banner-message')} color: var(--color-fg); margin-top: var(--space-4); }
        .msg:empty { display: none; }
        ::slotted([slot="body"]) { margin-top: var(--space-8); }
        .actions { display: flex; flex-wrap: wrap; column-gap: var(--space-8); }
        .actions ::slotted(*) { margin-top: var(--space-8); }
        ::slotted([slot="trailing"]) { margin-left: var(--space-10); flex: none; }
        ${toneRules('tone', '', 'background: @bg; border-left-color: @bd;')}
        ${toneRules('tone', ' .ti', 'color: @fg;')}`,
    }),

    // ======================= design_system: buttons =========================================
    ...(() => {
      const btn = (cls, name, summary, bg, fg, bd) => mk({
        name, source: D + 'herdr_buttons.dart#' + name, summary,
        attrs: { ...DENS, enabled: BOOL('true', 'false'), expanded: BOOL('false', 'true') }, props: ['label'], sample: '',
        html: '<div class="b">{{label}}</div>',
        css: `:host { display: inline-flex; min-width: var(--w-touch-min); }
          :host([expanded="true"]) { display: flex; width: 100%; }
          .b { display: flex; align-items: center; justify-content: center; text-align: center; width: 100%;
            min-height: var(--h-tier1-portrait); padding: var(--space-8) var(--space-14); ${F('button')}
            background: ${bg}; color: ${fg}; ${bd ? `border: 1px solid ${bd};` : ''} border-radius: var(--radius-control); }
          :host([density="landscape"]) .b { min-height: var(--h-tier1-landscape); padding: var(--space-6) var(--space-12); ${F('button-compact')} border-radius: var(--radius-control-compact); }
          :host([enabled="false"]) .b { background: ${bg === 'transparent' ? 'transparent' : 'var(--color-surface-elevated)'}; color: var(--color-muted); border: 1px solid var(--color-border-strong); }`,
      });
      return {
        'x-herdr-primary-button': btn('p', 'HerdrPrimaryButton', 'Primary CTA: accent fill, 40dp (32dp landscape)', 'var(--color-accent)', 'var(--color-accent-fg)', ''),
        'x-herdr-secondary-button': btn('s', 'HerdrSecondaryButton', 'Secondary: surfaceElevated fill, accent border, 40dp (32dp landscape)', 'var(--color-surface-elevated)', 'var(--color-fg)', 'var(--color-accent)'),
        'x-herdr-danger-button': btn('d', 'HerdrDangerButton', 'Destructive action: danger fill', 'var(--color-danger)', 'var(--color-danger-fg)', ''),
        'x-herdr-danger-outline-button': btn('o', 'HerdrDangerOutlineButton', 'Destructive action: danger border and text', 'transparent', 'var(--color-danger)', 'var(--color-danger)'),
      };
    })(),
    'x-herdr-disabled-button': mk({
      name: 'HerdrDisabledButton', source: D + 'herdr_buttons.dart#HerdrDisabledButton',
      summary: 'Dashed, transparent, non-interactive button slot (future / unavailable actions)',
      attrs: { ...DENS, expanded: BOOL('false', 'true') }, props: ['label'], sample: '',
      html: '<div class="b">{{label}}</div>',
      css: `:host { display: inline-flex; min-width: var(--w-touch-min); }
        :host([expanded="true"]) { display: flex; width: 100%; }
        .b { display: flex; align-items: center; justify-content: center; text-align: center; width: 100%; min-height: var(--h-tier1-portrait);
          padding: var(--space-8) var(--space-12); ${F('button-disabled')} color: var(--color-muted); border: 1px dashed var(--color-border-strong); }
        :host([density="landscape"]) .b { min-height: var(--h-tier1-landscape); padding: var(--space-6) var(--space-10); ${F('button-compact')} }`,
    }),
    'x-herdr-inline-cli-button': mk({
      name: 'HerdrInlineCliButton', source: D + 'herdr_buttons.dart#HerdrInlineCliButton',
      summary: 'Dense-chrome inline action: host rows (36dp), row actions (32/28dp), bar controls (28/24dp), square icon control',
      attrs: { variant: ['secondary', 'accent', 'danger', 'danger-outline'], size: ['host', 'inline', 'bar', 'icon'], ...DENS, enabled: BOOL('true', 'false') },
      props: ['label'], sample: '',
      html: '<div class="b">{{label}}</div>',
      css: `:host { display: inline-flex; }
        .b { display: flex; align-items: center; justify-content: center; text-align: center; ${ELL} ${F('button-compact')}
          min-width: var(--w-inline-cli); min-height: var(--h-inline-cli); padding: var(--space-4) var(--space-8); border-radius: var(--radius-control-compact);
          background: var(--color-surface-elevated); color: var(--color-fg); border: 1px solid var(--color-border-strong); }
        :host([size="inline"]) .b { min-height: var(--h-inline-row-portrait); }
        :host([size="inline"][density="landscape"]) .b { min-height: var(--h-inline-row-landscape); }
        :host([size="bar"]) .b { min-height: var(--h-bar-control-portrait); padding: 0 var(--space-7); }
        :host([size="bar"][density="landscape"]) .b { min-height: var(--h-bar-control-landscape); }
        :host([size="icon"]) .b { min-width: var(--w-icon-control); min-height: var(--h-bar-control-portrait); padding: 0 var(--space-6); ${F('close')} }
        :host([size="icon"][density="landscape"]) .b { min-height: var(--h-bar-control-landscape); }
        :host([variant="accent"]) .b { background: var(--color-accent); color: var(--color-accent-fg); border: 0; }
        :host([variant="danger"]) .b { background: var(--color-danger); color: var(--color-danger-fg); border: 0; }
        :host([variant="danger-outline"]) .b { background: transparent; color: var(--color-danger); border: 1px solid var(--color-danger); }
        :host([enabled="false"]) .b { background: var(--color-surface-elevated); color: var(--color-muted); border: 1px solid var(--color-border-strong); }
        :host([enabled="false"][variant="danger-outline"]) .b { background: transparent; }`,
    }),
    'x-herdr-top-bar-cell-button': mk({
      name: 'HerdrTopBarCellButton', source: D + 'herdr_buttons.dart#HerdrTopBarCellButton',
      summary: 'Top bar cell trigger: mono label, optional status dot, active 2px accent rule, tone fill',
      attrs: { ...DENS, active: BOOL('false', 'true'), tone: ['none', 'accent', 'danger', 'warn'], 'dot-tone': ['none', ...TONE_LIST], enabled: BOOL('true', 'false'), 'left-border': BOOL('false', 'true'), 'right-border': BOOL('false', 'true') },
      props: ['label'], sample: '',
      html: '<span class="d"></span><span class="t">{{label}}</span>',
      css: `:host { display: flex; align-items: center; justify-content: center; height: var(--h-tier1-portrait); min-width: var(--w-topbar-cell-min);
          padding: 0 var(--space-9); background: transparent; color: var(--color-fg); }
        :host([density="landscape"]) { height: var(--h-tier1-landscape); padding: 0 var(--space-8); }
        .t { ${F('cell')} color: inherit; ${ELL} }
        .d { display: none; flex: none; width: var(--size-status-dot); height: var(--size-status-dot); margin-right: var(--space-5); }
        :host([tone="accent"]) { background: var(--color-accent); color: var(--color-accent-fg); }
        :host([tone="danger"]) { background: var(--color-danger-bg); color: var(--color-danger); }
        :host([tone="warn"]) { background: var(--color-warn-bg); color: var(--color-warn); }
        :host([enabled="false"]) { color: var(--color-muted); }
        :host([enabled="false"][tone="accent"]) { background: var(--color-surface-elevated); }
        :host([active="true"]) { background: var(--color-surface-elevated); color: var(--color-accent); border-bottom: var(--border-width-accent) solid var(--color-accent); }
        :host([left-border="true"]) { border-left: 1px solid var(--color-border); }
        :host([right-border="true"]) { border-right: 1px solid var(--color-border); }
        :host(:not([dot-tone="none"])) .d { display: block; }
        ${toneRules('dot-tone', ' .d', 'background: @fg;')}`,
    }),
    'x-herdr-entity-switch-bar': mk({
      name: 'HerdrEntitySwitchBar', source: D + 'herdr_buttons.dart#HerdrEntitySwitchBar',
      summary: 'Two-segment entity switcher (AGENTS (N) | SHELLS (M)), 40dp (32dp landscape)',
      attrs: { ...DENS, active: ['left', 'right'] }, props: ['left-label', 'right-label'], sample: '',
      html: '<div class="seg l">{{left-label}}</div><div class="seg r">{{right-label}}</div>',
      css: `:host { display: flex; align-items: stretch; height: var(--h-tier1-portrait); background: var(--color-surface); border-bottom: 1px solid var(--color-border); }
        :host([density="landscape"]) { height: var(--h-tier1-landscape); }
        .seg { flex: 1 1 0; min-width: 0; display: flex; align-items: center; justify-content: center; padding: 0 var(--space-8); ${F('cell')} color: var(--color-fg); ${ELL} }
        .l { border-right: 1px solid var(--color-border); }
        :host([active="left"]) .l, :host([active="right"]) .r { background: var(--color-surface-elevated); color: var(--color-accent); border-bottom: var(--border-width-accent) solid var(--color-accent); }`,
    }),
    'x-herdr-footer-bar': mk({
      name: 'HerdrFooterBar', source: D + 'herdr_buttons.dart#HerdrFooterBar',
      summary: 'Pinned action grid: up to 4 buttons in 2 columns, an odd trailing button spans the width',
      attrs: { ...DENS, 'top-border': BOOL('true', 'false'), constrained: BOOL('false', 'true') },
      sample: '<x-herdr-secondary-button label="CANCEL"></x-herdr-secondary-button><x-herdr-primary-button label="SAVE"></x-herdr-primary-button>',
      html: '<div class="g"><slot></slot></div>',
      css: `:host { display: block; flex: none; background: var(--color-surface); padding: var(--space-12) var(--space-14); }
        :host([density="landscape"]) { padding: var(--space-10) var(--space-14); }
        :host([top-border="true"]) { border-top: 1px solid var(--color-border); }
        .g { display: grid; grid-template-columns: 1fr 1fr; gap: var(--space-8); margin: 0 auto; }
        :host([constrained="true"]) .g { max-width: var(--w-footer-content-max); }
        ::slotted(*) { display: flex; width: 100%; min-width: 0; }
        ::slotted(:nth-child(odd):last-child) { grid-column: span 2; }`,
    }),

    // ======================= design_system: icons / data ===================================
    'x-herdr-agent-icon': mk({
      name: 'HerdrAgentIcon', source: D + 'herdr_icons.dart#HerdrAgentIcon',
      summary: 'Monochrome agent family glyph (size-icon-s) (claude, codex, agy, generic)',
      attrs: { glyph: ['claude', 'codex', 'agy', 'generic'], selected: BOOL('false', 'true') }, sample: '',
      html: `<svg class="claude" viewBox="0 0 16 16" stroke-width="1.4"><path d="M8 1.4V5.2M8 10.8V14.6M1.4 8H5.2M10.8 8H14.6M3.3 3.3L6 6M10 10L12.7 12.7M12.7 3.3L10 6M6 10L3.3 12.7"/></svg>
        <svg class="codex" viewBox="0 0 16 16" stroke-width="1.25"><g id="p"><path d="M6.4 5.2V3.4A1.9 1.9 0 0 1 10.1 2.8L11.5 3.6L9.3 6.8"/></g>
          <path transform="rotate(60 8 8)" d="M6.4 5.2V3.4A1.9 1.9 0 0 1 10.1 2.8L11.5 3.6L9.3 6.8"/><path transform="rotate(120 8 8)" d="M6.4 5.2V3.4A1.9 1.9 0 0 1 10.1 2.8L11.5 3.6L9.3 6.8"/>
          <path transform="rotate(180 8 8)" d="M6.4 5.2V3.4A1.9 1.9 0 0 1 10.1 2.8L11.5 3.6L9.3 6.8"/><path transform="rotate(240 8 8)" d="M6.4 5.2V3.4A1.9 1.9 0 0 1 10.1 2.8L11.5 3.6L9.3 6.8"/>
          <path transform="rotate(300 8 8)" d="M6.4 5.2V3.4A1.9 1.9 0 0 1 10.1 2.8L11.5 3.6L9.3 6.8"/></svg>
        <svg class="agy" viewBox="0 0 16 16" stroke-width="1.45"><path d="M2.8 13.4L7.2 2.8Q8 1.5 8.8 2.8L13.2 13.4"/><path d="M4.6 10.2Q8 7.9 11.4 10.2"/></svg>
        <svg class="generic" viewBox="0 0 16 16" stroke-width="1.35" stroke-linecap="square" stroke-linejoin="miter"><path d="M8 2L14 8L8 14L2 8Z"/><rect x="6.75" y="6.75" width="2.5" height="2.5" fill="currentColor" stroke="none"/></svg>`,
      css: `:host { display: inline-block; flex: none; width: var(--size-agent-icon); height: var(--size-agent-icon); color: var(--color-muted); line-height: 0; }
        :host([selected="true"]) { color: var(--color-fg); }
        svg circle { fill: currentColor; stroke: none; }
      svg { display: none; width: 100%; height: 100%; fill: none; stroke: currentColor; stroke-linecap: round; stroke-linejoin: round; }
        :host([glyph="claude"]) .claude, :host([glyph="codex"]) .codex, :host([glyph="agy"]) .agy, :host([glyph="generic"]) .generic { display: block; }`,
    }),
    'x-herdr-mono-box': mk({
      name: 'HerdrMonoBox', source: D + 'herdr_data.dart#HerdrMonoBox',
      summary: 'Bordered bg-tinted box of selectable monospace text (fingerprints, host targets, check URLs)',
      attrs: { danger: BOOL('false', 'true') }, props: ['text'], sample: '',
      html: '{{text}}',
      css: `:host { display: block; background: var(--color-bg); border: 1px solid var(--color-border-strong); border-radius: var(--radius-control);
          padding: var(--space-10) var(--space-12); ${F('mono-body')} color: var(--color-fg); overflow-wrap: anywhere; }
        :host([danger="true"]) { border-color: var(--color-danger); }`,
    }),
    'x-herdr-key-value-list': mk({
      name: 'HerdrKeyValueList', source: D + 'herdr_data.dart#HerdrKeyValueList',
      summary: 'Aligned label / value rows: surfaceElevated key column, surface value column, 1px divider',
      attrs: { dividers: BOOL('true', 'false') },
      sample: '<x-herdr-key-value-row label="Host" value="litua"></x-herdr-key-value-row>',
      html: '<slot></slot>',
      css: `:host { display: flex; flex-direction: column; align-items: stretch; }
        :host([dividers="false"]) ::slotted(*) { border-bottom: 0; }`,
    }),
    'x-herdr-key-value-row': mk({
      name: 'HerdrKeyValueRow', source: D + 'herdr_data.dart#HerdrKeyValueRow',
      summary: 'One row of HerdrKeyValueList: label, value (ui or mono) or a value widget in slot "value"',
      attrs: { font: ['ui', 'mono'], 'label-width': ['112', '84'] }, props: ['label', 'value'], sample: '',
      html: '<div class="k">{{label}}</div><div class="v"><span class="t">{{value}}</span><slot name="value"></slot></div>',
      css: `:host { display: flex; align-items: stretch; background: var(--color-surface); border-bottom: 1px solid var(--color-border); }
        :host([label-width="84"]) .k { width: var(--w-kv-label-compact); }
        .k { flex: none; width: var(--w-kv-label); display: flex; align-items: center; padding: var(--space-8) var(--space-12);
          background: var(--color-surface-elevated); border-right: 1px solid var(--color-border); ${F('kv-label')} color: var(--color-muted); }
        .v { flex: 1 1 0; min-width: 0; display: flex; align-items: center; padding: var(--space-8) var(--space-12); background: var(--color-surface); }
        .t { ${F('kv-value-ui')} color: var(--color-fg); overflow-wrap: anywhere; }
        :host([font="mono"]) .t { ${F('kv-value-mono')} }
        .t:empty { display: none; }`,
    }),

    // ======================= design_system: scaffold ======================================
    'x-herdr-scaffold': mk({
      name: 'HerdrScaffold', source: D + 'herdr_scaffold.dart#HerdrScaffold',
      summary: 'Root screen: bg, optional app bar (slot "appbar"), body, bottom bar (slot "bottom")',
      sample: '<x-text>Body</x-text>',
      html: '<slot name="appbar"></slot><div class="body"><slot></slot></div><slot name="bottom"></slot>',
      css: `:host { display: flex; flex-direction: column; flex: 1 1 auto; min-height: 0; background: var(--color-bg); }
        .body { flex: 1 1 0; min-height: 0; display: flex; flex-direction: column; overflow: hidden; }
        ::slotted([slot="appbar"]), ::slotted([slot="bottom"]) { flex: none; }`,
    }),
    'x-herdr-top-bar': mk({
      name: 'HerdrTopBar', source: D + 'herdr_scaffold.dart#HerdrTopBar',
      summary: 'Fixed 3-slot top bar, 40dp (32dp landscape): pinned leading + trailing (slots), scrolling middle (default slot)',
      attrs: { ...DENS, 'title-layout': ['workspace'] },
      sample: '<x-herdr-popover-button slot="leading" label="ALL HOSTS"></x-herdr-popover-button><x-herdr-top-bar-cell-button label="ALL" active="true"></x-herdr-top-bar-cell-button><x-herdr-top-bar-cell-button slot="trailing" label="!2" tone="danger"></x-herdr-top-bar-cell-button>',
      html: '<div class="l"><slot name="leading"></slot></div><div class="m"><slot></slot></div><div class="t"><slot name="trailing"></slot></div>',
      css: `:host { display: flex; align-items: stretch; flex: none; height: var(--h-tier1-portrait); background: var(--color-surface); border-bottom: 1px solid var(--color-border); }
        :host([density="landscape"]) { height: var(--h-tier1-landscape); }
        .l, .t { display: flex; align-items: stretch; flex: none; }
        .m { display: flex; align-items: stretch; flex: 1 1 0; min-width: 0; overflow-x: auto; overflow-y: hidden; scrollbar-width: none; }
        :host([title-layout="workspace"]) {
          display: grid;
          grid-template-columns: minmax(max-content, 1fr) minmax(0, max-content) minmax(max-content, 1fr);
        }
        :host([title-layout="workspace"]) .m {
          justify-content: center;
          overflow: hidden;
          padding-inline: var(--space-8);
        }
        :host([title-layout="workspace"]) .t { justify-content: flex-end; }
        ::slotted([slot="leading"]:last-child) { border-right: 1px solid var(--color-border); }
        ::slotted([slot="trailing"]:first-child) { border-left: 1px solid var(--color-border); }`,
    }),
    'x-herdr-workspace-title': mk({
      name: 'HerdrWorkspaceTitle', source: D + 'herdr_scaffold.dart#HerdrWorkspaceTitle',
      summary: 'Centered workspace feed title with the host subtitle above the workspace name.',
      attrs: DENS,
      props: ['host', 'workspace'],
      sample: '',
      html: '<div class="host">{{host}}</div><div class="workspace">{{workspace}}</div>',
      css: `:host {
          display: flex;
          min-width: 0;
          flex-direction: column;
          justify-content: center;
          text-align: center;
          color: var(--color-fg);
          pointer-events: none;
        }
        .host, .workspace {
          white-space: nowrap;
          overflow: hidden;
          text-overflow: ellipsis;
        }
        .host { font: var(--text-appbar-subtitle); color: var(--color-muted); }
        .workspace { font: var(--text-bar-title); letter-spacing: var(--ls-bar-title); }`,
    }),
    'x-herdr-telemetry-bar': mk({
      name: 'HerdrTelemetryBar', source: D + 'herdr_scaffold.dart#HerdrTelemetryBar',
      summary: 'Telemetry / scope info strip, 32dp (26dp landscape): leading (default slot) + trailing (slot)',
      attrs: { ...DENS, 'top-border': BOOL('false', 'true'), 'bottom-border': BOOL('true', 'false') },
      sample: '<x-text variant="inherit">all hosts · 4 agents</x-text>',
      html: '<div class="l"><slot></slot></div><div class="t"><slot name="trailing"></slot></div>',
      css: `:host { display: flex; align-items: center; flex: none; height: var(--h-tier2-portrait); padding: 0 var(--space-10); background: var(--color-surface);
          ${F('telemetry')} color: var(--color-muted); }
        :host([density="landscape"]) { height: var(--h-tier2-landscape); ${F('telemetry-compact')} }
        :host([top-border="true"]) { border-top: 1px solid var(--color-border); }
        :host([bottom-border="true"]) { border-bottom: 1px solid var(--color-border); }
        .l { flex: 1 1 0; min-width: 0; display: block; ${ELL} }
        .t { flex: none; display: flex; align-items: center; }
        ::slotted([slot="trailing"]:first-child) { margin-left: var(--space-6); }`,
    }),
    'x-herdr-peek-bar': mk({
      name: 'HerdrPeekBar', source: D + 'herdr_scaffold.dart#HerdrPeekBar',
      summary: 'Bottom peek / jump bar, 32dp (26dp landscape), surfaceElevated with top and bottom rules',
      attrs: DENS,
      sample: '<x-text variant="inherit">NEXT BLK · api</x-text>',
      html: '<div class="l"><slot></slot></div><div class="t"><slot name="trailing"></slot></div>',
      css: `:host { display: flex; align-items: center; flex: none; height: var(--h-tier2-portrait); padding: 0 var(--space-10); background: var(--color-surface-elevated);
          border-top: 1px solid var(--color-border); border-bottom: 1px solid var(--color-border); ${F('peek')} color: var(--color-fg); }
        :host([density="landscape"]) { height: var(--h-tier2-landscape); }
        .l { flex: 1 1 0; min-width: 0; display: block; ${ELL} }
        .t { flex: none; display: flex; align-items: center; }
        ::slotted([slot="trailing"]:first-child) { margin-left: var(--space-8); }`,
    }),

    // ======================= design_system: surfaces =======================================
    'x-herdr-card': mk({
      name: 'HerdrCard', source: D + 'herdr_surfaces.dart#HerdrCard',
      summary: 'Bordered square card: surface (standard) or surfaceElevated (muted), 14dp padding',
      attrs: { variant: ['standard', 'muted'], padding: ['14', '0', ...SP.filter((n) => n !== '14')] },
      sample: '<x-text>Content</x-text>',
      html: '<slot></slot>',
      css: `:host { display: block; background: var(--color-surface); outline: 1px solid var(--color-border); outline-offset: -1px; border-radius: var(--radius-card); }
        :host([variant="muted"]) { background: var(--color-surface-elevated); }
        ${spaceRules(':host([padding="@"])', 'padding')}
        :host([padding="0"]) { padding: 0; }`,
    }),
    'x-herdr-collapsible-section': mk({
      name: 'HerdrCollapsibleSection', source: D + 'herdr_surfaces.dart#HerdrCollapsibleSection',
      summary: 'Expandable section, 40dp (32dp landscape) header, recessed bg body when expanded',
      attrs: { ...DENS, expanded: BOOL('false', 'true') }, props: ['title', 'subtitle'],
      sample: '<x-text variant="mono-muted">Body</x-text>',
      html: '<div class="h"><div class="l"><span class="t">{{title}}</span><span class="s">{{subtitle}}</span></div><span class="c"></span></div><div class="b"><slot></slot></div>',
      css: `:host { display: block; background: var(--color-surface); outline: 1px solid var(--color-border); outline-offset: -1px; border-radius: var(--radius-control); overflow: hidden; }
        :host([expanded="true"]) { outline-color: var(--color-border-strong); }
        .h { display: flex; align-items: center; min-height: var(--h-tier1-portrait); min-width: var(--w-touch-min); padding: 0 var(--space-12); }
        :host([density="landscape"]) .h { min-height: var(--h-tier1-landscape); }
        .l { flex: 1 1 0; min-width: 0; display: flex; align-items: center; }
        .t { ${F('section-title')} letter-spacing: var(--ls-cue); color: var(--color-fg); ${ELL} flex: none; max-width: 100%; }
        .s { ${F('subtitle')} color: var(--color-muted); margin-left: var(--space-8); flex: 1 1 0; ${ELL} }
        .s:empty { display: none; }
        .c { flex: none; margin-left: var(--space-8); ${F('chevron-sm')} color: var(--color-muted); }
        :host([expanded="true"]) .c { color: var(--color-accent); }
        .b { display: none; padding: var(--space-12); background: var(--color-bg); border-top: 1px solid var(--color-border); }
        :host([expanded="true"]) .b { display: block; }`,
    }),
    'x-herdr-section-header': mk({
      name: 'HerdrSectionHeader', source: D + 'herdr_surfaces.dart#HerdrSectionHeader',
      summary: 'Fixed-height uppercase CLI section header, 40dp (32dp landscape), optional trailing slot and flush close',
      attrs: { variant: ['section', 'sheet-title'], tone: TONE_LIST, ...DENS, close: BOOL('false', 'true') }, props: ['title'],
      sample: '',
      html: '<div class="t">{{title}}</div><div class="a"><slot name="trailing"></slot></div><div class="x">×</div>',
      css: `:host { display: flex; align-items: center; flex: none; height: var(--h-tier1-portrait); padding: 0 var(--space-10); background: var(--color-bg); border-bottom: 1px solid var(--color-border-strong); }
        :host([density="landscape"]) { height: var(--h-tier1-landscape); }
        :host([close="true"]) { padding-right: 0; }
        :host([variant="sheet-title"]) { background: var(--color-surface-elevated); }
        .t { flex: 1 1 0; min-width: 0; ${F('header-section')} letter-spacing: var(--ls-header-section); text-transform: uppercase; color: var(--color-fg); ${ELL} }
        :host([variant="sheet-title"]) .t { ${F('header-sheet')} letter-spacing: var(--ls-header-sheet); }
        :host([variant="section"][tone="danger"]) .t { color: var(--color-danger); } :host([variant="section"][tone="warn"]) .t { color: var(--color-warn); }
        :host([variant="section"][tone="ok"]) .t { color: var(--color-ok); } :host([variant="section"][tone="accent"]) .t { color: var(--color-accent); }
        :host([variant="sheet-title"][tone="danger"]) .t { color: var(--color-danger); }
        .a { flex: none; display: flex; align-items: center; }
        ::slotted([slot="trailing"]:first-child) { margin-left: var(--space-6); }
        .x { display: none; flex: none; align-items: center; justify-content: center; width: var(--h-tier1-portrait); height: var(--h-tier1-portrait); ${F('close')} color: var(--color-muted); }
        :host([density="landscape"]) .x { width: var(--h-tier1-landscape); height: var(--h-tier1-landscape); }
        :host([close="true"]) .x { display: flex; }`,
    }),
    'x-herdr-workspace-group': mk({
      name: 'HerdrWorkspaceGroup', source: D + 'herdr_surfaces.dart#HerdrWorkspaceGroup',
      summary: 'Framed 1px borderStrong workspace card: one header (slot "header") and its rows; the last row drops its bottom rule',
      sample: '<x-herdr-workspace-header slot="header" title="1:api" context="3 agents"></x-herdr-workspace-header>',
      html: '<slot name="header"></slot><slot></slot>',
      css: `:host { display: flex; flex-direction: column; align-items: stretch; padding: 1px; background: var(--color-surface); outline: 1px solid var(--color-border-strong); outline-offset: -1px; }
        ::slotted(:last-child) { border-bottom: 0; }`,
    }),
    'x-herdr-workspace-header': mk({
      name: 'HerdrWorkspaceHeader', source: D + 'herdr_surfaces.dart#HerdrWorkspaceHeader',
      summary: 'Workspace card header, 36dp (32dp landscape): title, right-aligned context, chevron',
      attrs: { ...DENS, chevron: BOOL('true', 'false') }, props: ['title', 'context'], sample: '',
      html: '<span class="t">{{title}}</span><span class="c">{{context}}</span><span class="sp"></span><span class="g">›</span>',
      css: `:host { display: flex; align-items: center; height: var(--h-workspace-header-portrait); padding: 0 var(--space-10); background: var(--color-surface-elevated); border-bottom: 1px solid var(--color-border); }
        :host([density="landscape"]) { height: var(--h-workspace-header-landscape); padding: 0 var(--space-8); }
        .t { flex: 0 1 auto; min-width: 0; ${F('ws-title')} color: var(--color-fg); ${ELL} }
        .c { flex: 2 1 0; min-width: 0; margin-left: var(--space-8); text-align: right; ${F('ws-context')} color: var(--color-muted); ${ELL} }
        .c:empty { display: none; }
        .sp { flex: 1 1 0; }
        .c:not(:empty) + .sp { display: none; }
        .g { flex: none; margin-left: var(--space-8); ${F('chevron')} color: var(--color-muted); }
        :host([chevron="false"]) .g { display: none; }`,
    }),
    'x-herdr-agent-row': mk({
      name: 'HerdrAgentRow', source: D + 'herdr_surfaces.dart#HerdrAgentRow',
      summary: 'Uniform Agent / Shell row, 48dp (44dp landscape): status dot, optional agent glyph, name, chips (slot), subtitle, chevron',
      attrs: { tone: TONE_LIST, ...DENS, selected: BOOL('false', 'true'), glyph: ['none', 'claude', 'codex', 'agy', 'generic'], chevron: BOOL('true', 'false'), 'chevron-glyph': ['▸', '▾', '▴'], 'subtitle-font': ['ui', 'mono'], 'bottom-border': BOOL('true', 'false') },
      props: ['name', 'subtitle'],
      sample: '<x-herdr-chip slot="chips" tone="ok" label="API" value="up"></x-herdr-chip>',
      html: `<div class="m"><div class="line"><span class="d"></span><x-herdr-agent-icon glyph="{{glyph}}" selected="{{selected}}"></x-herdr-agent-icon><span class="n">{{name}}</span><slot name="chips"></slot></div><div class="sub">{{subtitle}}</div></div>
        <slot name="trailing"></slot><span class="g">{{chevron-glyph}}</span>`,
      css: `:host { display: flex; align-items: center; height: var(--h-row-portrait); padding: 0 var(--space-12) 0 var(--space-14); background: var(--color-surface); border-bottom: 1px solid var(--color-border); }
        :host([density="landscape"]) { height: var(--h-row-landscape); padding: 0 var(--space-10); }
        :host([selected="true"]) { background: var(--color-selected-row); border-right: var(--border-width-accent) solid var(--color-accent); }
        :host([bottom-border="false"]) { border-bottom: 0; }
        .m { flex: 1 1 0; min-width: 0; display: flex; flex-direction: column; justify-content: center; }
        .line { display: flex; align-items: center; gap: var(--space-6); height: var(--h-chip); min-width: 0; }
        .d { flex: none; width: var(--size-status-dot); height: var(--size-status-dot); }
        x-herdr-agent-icon { display: none; }
        :host(:not([glyph="none"])) x-herdr-agent-icon { display: inline-block; }
        .n { flex: 0 1 auto; min-width: 0; ${F('row-title')} color: var(--color-fg); ${ELL} }
        .sub { ${F('row-subtitle')} color: var(--color-muted); margin-top: var(--space-2); ${ELL} }
        .sub:empty { display: none; }
        :host([subtitle-font="mono"]) .sub { ${F('row-meta')} }
        :host([selected="true"]) .sub { color: var(--color-fg); }
        ::slotted([slot="trailing"]) { flex: none; margin-left: var(--space-8); }
        .g { flex: none; width: var(--w-chevron); margin-left: var(--space-8); text-align: center; ${F('chevron')} color: var(--color-muted); }
        :host([chevron="false"]) .g { display: none; }
        :host([tone="danger"]) .g { color: var(--color-accent); }
        ${toneRules('tone', ' .d', 'background: @fg;')}`,
    }),
    'x-herdr-cli-row': mk({
      name: 'HerdrCliRow', source: D + 'herdr_surfaces.dart#HerdrCliRow',
      summary: 'Uniform CLI table row, min 48dp (44dp landscape): optional dot, leading / trailing chips, mono meta, subtitle (2 lines), actions',
      attrs: { tone: TONE_LIST, ...DENS, 'leading-dot': BOOL('false', 'true'), selected: BOOL('false', 'true'), 'bottom-border': BOOL('true', 'false') },
      props: ['title', 'meta', 'subtitle'],
      sample: '<x-herdr-chip slot="trailing-chips" tone="ok" label="LIVE"></x-herdr-chip>',
      html: `<div class="m"><div class="line"><span class="d"></span><slot name="leading-chips"></slot><span class="n">{{title}}</span><slot name="trailing-chips"></slot></div>
          <div class="meta">{{meta}}</div><div class="sub">{{subtitle}}</div></div>
        <div class="a"><slot name="actions"></slot></div><slot name="trailing"></slot>`,
      css: `:host { display: flex; align-items: center; min-height: var(--h-row-portrait); padding: var(--space-6) var(--space-12) var(--space-6) var(--space-14); background: var(--color-surface); border-bottom: 1px solid var(--color-border); }
        :host([density="landscape"]) { min-height: var(--h-row-landscape); padding: var(--space-4) var(--space-10); }
        :host([selected="true"]) { background: var(--color-selected-row); border-right: var(--border-width-accent) solid var(--color-accent); }
        :host([bottom-border="false"]) { border-bottom: 0; }
        .m { flex: 1 1 0; min-width: 0; display: flex; flex-direction: column; align-items: stretch; }
        .line { display: flex; align-items: center; gap: var(--space-6); min-width: 0; }
        .d { display: none; flex: none; width: var(--size-status-dot); height: var(--size-status-dot); }
        :host([leading-dot="true"]) .d { display: block; }
        .n { flex: 0 1 auto; min-width: 0; ${F('row-title')} color: var(--color-fg); ${ELL} }
        .meta { ${F('row-meta')} color: var(--color-muted); margin-top: var(--space-2); ${ELL} }
        .sub { ${F('row-subtitle')} color: var(--color-muted); margin-top: var(--space-2); display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; }
        :host([selected="true"]) .sub { color: var(--color-fg); }
        .meta:empty, .sub:empty { display: none; }
        .a { flex: none; display: flex; align-items: center; gap: var(--space-6); }
        ::slotted([slot="actions"]:first-child) { margin-left: var(--space-8); }
        ::slotted([slot="trailing"]) { flex: none; margin-left: var(--space-8); }
        ${toneRules('tone', ' .d', 'background: @fg;')}`,
    }),

    // ======================= design_system: inputs =========================================
    'x-herdr-text-field': mk({
      name: 'HerdrTextField', source: D + 'herdr_inputs.dart#HerdrTextField',
      summary: 'Labeled CLI field, 40dp (32dp landscape) single line: label, required star, trailing tag, hint, error, SHOW/HIDE toggle',
      attrs: { ...DENS, lines: ['single', 'multi'], required: BOOL('false', 'true'), 'read-only': BOOL('false', 'true'), focused: BOOL('false', 'true'), 'visibility-toggle': ['none', 'show', 'hide'] },
      props: ['label', 'value', 'hint', 'error', 'trailing-tag'], sample: '',
      html: `<div class="hd"><span class="lb">{{label}}</span><span class="rq"></span><span class="sp"></span><span class="tg">{{trailing-tag}}</span></div>
        <div class="e">{{error}}</div>
        <div class="box"><span class="val">{{value}}</span><span class="hint">{{hint}}</span><span class="vis"></span></div>`,
      css: `:host { display: flex; flex-direction: column; align-items: stretch; }
        .tg { ${F('field-tag')} letter-spacing: var(--ls-tag); color: var(--color-muted); margin-left: var(--space-6); }
        .tg:empty { display: none; }
        .hd { order: 1; display: flex; align-items: baseline; margin-bottom: var(--space-6); }
        .lb { ${F('mono-label')} color: var(--color-muted); ${ELL} }
        .rq { display: none; ${F('mono-label')} color: var(--color-accent); white-space: pre; }
        .rq::after { content: " *"; }
        :host([required="true"]) .rq { display: inline; }
        :host([visibility-toggle="show"]) .val { -webkit-text-security: disc; }
        .sp { flex: 1 1 0; }
        .box { order: 2; display: flex; align-items: center; min-height: var(--h-tier1-portrait); padding: 0 var(--space-10);
          background: var(--color-surface); border: 1px solid var(--color-border-strong); border-radius: var(--radius-control); ${F('field-input')} color: var(--color-fg); }
        :host([density="landscape"]) .box { min-height: var(--h-tier1-landscape); }
        :host([lines="multi"]) .box { align-items: flex-start; min-height: var(--h-text-field-multi); padding: var(--space-10); }
        .val { flex: 1 1 0; min-width: 0; overflow-wrap: anywhere; }
        .hint { flex: 1 1 0; min-width: 0; color: var(--color-muted); }
        .val:not(:empty) + .hint { display: none; }
        .val:not(:empty) ~ .hint { display: none; }
        .val:empty { display: none; }
        .vis { display: none; align-self: stretch; align-items: center; justify-content: center; flex: none; min-width: var(--w-touch-min); margin-left: auto; padding: 0 var(--space-8);
          ${F('mono-body')} color: var(--color-accent); }
        :host([visibility-toggle="show"]) .vis, :host([visibility-toggle="hide"]) .vis { display: flex; }
        :host([visibility-toggle="show"]) .vis::after { content: "SHOW"; }
        :host([visibility-toggle="hide"]) .vis::after { content: "HIDE"; }
        :host(:not([visibility-toggle="none"])) .box { padding-right: 0; }
        :host([read-only="true"]) .box { background: var(--color-surface-elevated); border-color: var(--color-border); color: var(--color-muted); }
        :host([focused="true"]) .box { border: var(--border-width-focus) solid var(--color-accent); }
        :host([focused="true"][read-only="true"]) .box { border: 1px solid var(--color-border-strong); }
        .e { order: 3; ${F('field-error')} color: var(--color-danger); margin-top: var(--space-4); }
        .e:empty { display: none; }
        .e:not(:empty) + .box { border-color: var(--color-danger); }
        :host([focused="true"]) .e:not(:empty) + .box { border: 1px solid var(--color-danger); }`,
    }),
    'x-herdr-read-only-badge': mk({
      name: 'HerdrReadOnlyBadge', source: D + 'herdr_inputs.dart#HerdrReadOnlyBadge',
      summary: 'Read-only field summary row, 40dp (32dp landscape), optional field label and status badge',
      attrs: { ...DENS, 'badge-tone': TONE_LIST }, props: ['label', 'field-label', 'badge-text'], sample: '',
      html: `<div class="hd"><span class="fl">{{field-label}}</span></div>
        <div class="box"><span class="t">{{label}}</span><x-herdr-status-pill tone="{{badge-tone}}" label="{{badge-text}}"></x-herdr-status-pill></div>`,
      css: `:host { display: flex; flex-direction: column; align-items: stretch; }
        .hd { display: flex; align-items: baseline; margin-bottom: var(--space-6); }
        .hd:has(.fl:empty) { display: none; }
        .fl { flex: 1 1 0; min-width: 0; ${F('mono-label')} color: var(--color-muted); ${ELL} }
        .box { display: flex; align-items: center; min-height: var(--h-tier1-portrait); padding: var(--space-9) var(--space-10); background: var(--color-surface-elevated);
          border: 1px solid var(--color-border); border-radius: var(--radius-control); }
        :host([density="landscape"]) .box { min-height: var(--h-tier1-landscape); padding: var(--space-6) var(--space-10); }
        .t { flex: 1 1 0; min-width: 0; ${F('field-input')} color: var(--color-muted); }
        x-herdr-status-pill { flex: none; margin-left: var(--space-8); }
        x-herdr-status-pill[label=""] { display: none; }`,
    }),
    'x-herdr-switch': mk({
      name: 'HerdrSwitch', source: D + 'herdr_inputs.dart#HerdrSwitch',
      summary: 'Labeled binary toggle row, 48dp (40dp landscape): square thumb on an ON / OFF track',
      attrs: { ...DENS, on: BOOL('false', 'true'), enabled: BOOL('true', 'false') }, props: ['title', 'subtitle'], sample: '',
      html: '<div class="m"><div class="t">{{title}}</div><div class="s">{{subtitle}}</div></div><div class="track"><span class="th"></span><span class="st"></span></div>',
      css: `:host { display: flex; align-items: center; min-width: var(--w-touch-min); min-height: var(--h-switch-portrait); padding: var(--space-6) var(--space-12);
          background: var(--color-surface); border: 1px solid var(--color-border); border-radius: var(--radius-control); }
        :host([density="landscape"]) { min-height: var(--h-switch-landscape); }
        .m { flex: 1 1 0; min-width: 0; margin-right: var(--space-12); }
        .t { ${F('switch-title')} color: var(--color-fg); }
        :host([enabled="false"]) .t { color: var(--color-muted); }
        .s { ${F('switch-subtitle')} color: var(--color-muted); margin-top: var(--space-2); }
        .s:empty { display: none; }
        .track { flex: none; display: flex; align-items: center; justify-content: space-between; width: var(--w-switch-track); height: var(--h-switch-track); padding: var(--space-2);
          background: var(--color-surface-elevated); border: 1px solid var(--color-border-strong); }
        .th { width: var(--size-switch-thumb); height: var(--size-switch-thumb); background: var(--color-muted); }
        .st { padding: 0 var(--space-3); ${F('switch-state')} color: var(--color-muted); }
        .st::after { content: "OFF"; }
        :host([on="true"]) .track { flex-direction: row-reverse; background: var(--color-acc-on-elevated); border-color: var(--color-accent); }
        :host([on="true"]) .th { background: var(--color-accent); }
        :host([on="true"]) .st { color: var(--color-accent); }
        :host([on="true"]) .st::after { content: "ON"; }`,
    }),
    'x-herdr-form-section': mk({
      name: 'HerdrFormSection', source: D + 'herdr_inputs.dart#HerdrFormSection',
      summary: 'Uppercase CLI form kicker with a bottom rule, then spaced child controls',
      attrs: { spacing: ['10', '8', '12', '16'] }, props: ['title'],
      sample: '<x-herdr-text-field label="Host" value="litua"></x-herdr-text-field>',
      html: '<div class="hd"><span class="t">{{title}}</span><slot name="trailing"></slot></div><div class="c"><slot></slot></div>',
      css: `:host { display: flex; flex-direction: column; align-items: stretch; }
        .hd { display: flex; align-items: center; padding-bottom: var(--space-6); border-bottom: 1px solid var(--color-border); }
        .t { flex: 1 1 0; min-width: 0; ${F('form-kicker')} letter-spacing: var(--ls-form-kicker); text-transform: uppercase; color: var(--color-muted); ${ELL} }
        ::slotted([slot="trailing"]) { margin-left: var(--space-8); }
        .c { display: flex; flex-direction: column; align-items: stretch; margin-top: var(--space-12); gap: var(--space-10); }
        ${['8', '12', '16'].map((n) => `:host([spacing="${n}"]) .c { gap: ${v('space-' + n)}; }`).join('\n')}`,
    }),
    'x-herdr-segmented-control': mk({
      name: 'HerdrSegmentedControl', source: D + 'herdr_inputs.dart#HerdrSegmentedControl',
      summary: 'Framed equal-width options (48dp) with a 2px accent rule under the selected segment',
      sample: '<x-herdr-segment label="ONE" selected="true"></x-herdr-segment><x-herdr-segment label="TWO"></x-herdr-segment>',
      html: '<slot></slot>',
      css: `:host { display: flex; align-items: stretch; background: var(--color-surface); outline: 1px solid var(--color-border-strong); outline-offset: -1px; }
        ::slotted(*) { flex: 1 1 0; min-width: 0; }
        ::slotted(:first-child) { border-left: 0; }`,
    }),
    'x-herdr-segment': mk({
      name: 'HerdrSegmentedControl segment', source: D + 'herdr_inputs.dart#HerdrSegmentedControl',
      summary: 'One option of HerdrSegmentedControl.labels; selected is selectedIndex',
      attrs: { selected: BOOL('false', 'true'), enabled: BOOL('true', 'false') }, props: ['label'], sample: '',
      html: '{{label}}',
      css: `:host { display: flex; align-items: center; justify-content: center; text-align: center; min-width: var(--w-touch-min); min-height: var(--h-select); padding: var(--space-8);
          background: var(--color-surface); border-left: 1px solid var(--color-border); ${F('mono-strong')} color: var(--color-fg); }
        :host([enabled="false"]) { color: var(--color-muted); }
        :host([selected="true"]) { background: var(--color-surface-elevated); border-bottom: var(--border-width-accent) solid var(--color-accent); }
        :host([selected="true"][enabled="true"]) { color: var(--color-accent); }`,
    }),
    'x-herdr-select-field': mk({
      name: 'HerdrSelectField', source: D + 'herdr_inputs.dart#HerdrSelectField',
      summary: 'Tappable field summary of a choice made in a separate picker, 48dp: label, value, status pill, chevron',
      attrs: { enabled: BOOL('true', 'false'), 'status-tone': TONE_LIST, 'label-action': ['none', 'slot'] }, props: ['label', 'value', 'status-label'],
      sample: '',
      html: `<div class="hd"><span class="lb">{{label}}</span><slot name="label-action"></slot></div>
        <div class="box"><div class="m"><div class="l">{{label}}</div><div class="val">{{value}}</div></div>
        <x-herdr-status-pill tone="{{status-tone}}" label="{{status-label}}"></x-herdr-status-pill><span class="g">▾</span></div>`,
      css: `:host { display: flex; flex-direction: column; align-items: stretch; }
        .hd { display: none; align-items: center; margin-bottom: var(--space-6); }
        :host([label-action="slot"]) .hd { display: flex; }
        .lb { flex: 1 1 0; ${F('mono-body')} color: var(--color-muted); }
        .box { display: flex; align-items: center; min-width: var(--w-touch-min); min-height: var(--h-select); padding: var(--space-6) var(--space-10);
          background: var(--color-surface-elevated); outline: 1px solid var(--color-accent); outline-offset: -1px; }
        :host([enabled="false"]) .box { outline-color: var(--color-border-strong); }
        .m { flex: 1 1 0; min-width: 0; display: flex; flex-direction: column; }
        .l { ${F('mono-body')} color: var(--color-muted); }
        :host([label-action="slot"]) .l { display: none; }
        .val { ${F('mono-body')} color: var(--color-fg); overflow-wrap: anywhere; }
        :host([enabled="false"]) .val { color: var(--color-muted); }
        x-herdr-status-pill { flex: 0 1 auto; margin-left: var(--space-8); }
        x-herdr-status-pill[label=""] { display: none; }
        .g { flex: none; margin-left: var(--space-8); ${F('chevron')} color: var(--color-muted); }`,
    }),

    // ======================= design_system: dialogs and sheets =============================
    'x-herdr-dialog-actions': mk({
      name: '_DialogActionsGrid', source: D + 'herdr_dialog.dart#_DialogActionsGrid',
      summary: 'Modal action grid: 2 columns, 8dp gaps, an odd trailing button spans the width (put it in slot "actions" of HerdrModalDialog)',
      sample: '<x-herdr-secondary-button label="CANCEL"></x-herdr-secondary-button><x-herdr-primary-button label="OK"></x-herdr-primary-button>',
      html: '<slot></slot>',
      css: `:host { display: grid; grid-template-columns: 1fr 1fr; gap: var(--space-8); }
        ::slotted(*) { display: flex; width: 100%; min-width: 0; }
        ::slotted(:nth-child(odd):last-child) { grid-column: span 2; }`,
    }),
    'x-herdr-modal-dialog': mk({
      name: 'HerdrModalDialog', source: D + 'herdr_dialog.dart#HerdrModalDialog',
      summary: 'CLI modal over a barrier: 2px accent (3px danger) top rule, title (status in Semantics, no badge), scrolling body, 2-column actions (slot "actions")',
      attrs: { destructive: BOOL('false', 'true'), actions: BOOL('true', 'false') }, props: ['title'],
      sample: '<x-text>Body</x-text><x-herdr-dialog-actions slot="actions"><x-herdr-secondary-button label="CANCEL"></x-herdr-secondary-button><x-herdr-primary-button label="OK"></x-herdr-primary-button></x-herdr-dialog-actions>',
      html: `<div class="card"><div class="rule"></div><div class="fr"><div class="hd"><div class="t">{{title}}</div></div>
        <div class="dv"></div><div class="bd"><slot></slot></div><div class="ac"><div class="dv"></div><div class="ag"><slot name="actions"></slot></div></div></div></div>`,
      css: `:host { display: flex; align-items: center; justify-content: center; padding: var(--space-16); background: var(--color-scrim); }
        .card { width: 100%; max-width: var(--w-modal-max); max-height: 100%; display: flex; flex-direction: column; background: var(--color-surface); border-radius: var(--radius-modal); overflow: hidden; }
        .rule { flex: none; height: var(--border-width-accent); background: var(--color-accent); }
        :host([actions="false"]) .ac { display: none; }
        :host([destructive="true"]) .rule { height: var(--border-width-rail); background: var(--color-danger); }
        .fr { flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; border-left: 1px solid var(--color-border); border-right: 1px solid var(--color-border); border-bottom: 1px solid var(--color-border); }
        .hd { flex: none; display: flex; flex-direction: column; align-items: stretch; padding: var(--space-14) var(--space-14) var(--space-10); }
        .t { ${F('mono-title')} color: var(--color-fg); }
        .dv { flex: none; height: 1px; background: var(--color-border); }
        .bd { flex: 1 1 auto; min-height: 0; overflow-y: auto; padding: var(--space-14); scrollbar-width: none; display: flex; flex-direction: column; align-items: stretch; }
        .ac { flex: none; }
        .ag { padding: var(--space-14); }`,
    }),
    'x-herdr-bottom-sheet': mk({
      name: 'HerdrBottomSheet', source: D + 'herdr_dialog.dart#HerdrBottomSheet',
      summary: 'CLI bottom sheet over a barrier: 2px accent (3px danger) top rule, pinned header (slot "header"), scrolling body',
      attrs: { viewport: ['portrait', 'landscape', 'tablet'], 'danger-accent': BOOL('false', 'true') },
      sample: '<x-herdr-section-header slot="header" variant="sheet-title" title="Sheet"></x-herdr-section-header><x-text>Body</x-text>',
      html: '<div class="sheet"><div class="rule"></div><slot name="header"></slot><div class="bd"><slot></slot></div></div>',
      css: `:host { display: flex; align-items: flex-end; justify-content: center; background: var(--color-scrim); }
        .sheet { width: 100%; max-width: var(--w-sheet-max); max-height: var(--sheet-max-height-portrait); display: flex; flex-direction: column; background: var(--color-surface);
          border-left: 1px solid var(--color-border); border-right: 1px solid var(--color-border); overflow: hidden; }
        :host([viewport="landscape"]) .sheet { max-height: var(--sheet-max-height-landscape); }
        .rule { flex: none; height: var(--border-width-accent); background: var(--color-accent); }
        :host([danger-accent="true"]) .rule { height: var(--border-width-rail); background: var(--color-danger); }
        ::slotted([slot="header"]) { flex: none; }
        .bd { flex: 1 1 auto; min-height: 0; overflow-y: auto; scrollbar-width: none; display: flex; flex-direction: column; align-items: stretch; }`,
    }),
    'x-herdr-top-sheet': mk({
      name: 'HerdrTopSheet', source: D + 'herdr_dialog.dart#HerdrTopSheet',
      summary: 'CLI overlay sheet flush under the top bar (scrim starts below it): header, scrolling body, footer, 2px bottom rule; left / center / right at >= 600dp',
      attrs: { viewport: ['portrait', 'landscape', 'tablet'], alignment: ['center', 'start', 'end'], 'danger-accent': BOOL('false', 'true') },
      sample: '<x-herdr-section-header slot="header" variant="sheet-title" title="Sheet"></x-herdr-section-header><x-text>Body</x-text>',
      html: '<div class="sheet"><slot name="header"></slot><div class="bd"><slot></slot></div><slot name="footer"></slot><div class="rule"></div></div>',
      css: `:host { display: flex; align-items: flex-start; justify-content: center; background: var(--color-scrim-top); }
        .sheet { width: 100%; max-height: var(--top-sheet-max-height-portrait); display: flex; flex-direction: column; background: var(--color-surface); overflow: hidden; }
        :host([viewport="landscape"]) .sheet { max-height: 100%; }
        .rule { flex: none; height: var(--border-width-accent); background: var(--color-accent); }
        :host([danger-accent="true"]) .rule { background: var(--color-danger); }
        ::slotted([slot="header"]), ::slotted([slot="footer"]) { flex: none; }
        .bd { flex: 1 1 auto; min-height: 0; overflow-y: auto; scrollbar-width: none; display: flex; flex-direction: column; align-items: stretch; }
        ${['landscape', 'tablet'].map((vp) => `
        :host([viewport="${vp}"][alignment="start"]) { justify-content: flex-start; }
        :host([viewport="${vp}"][alignment="end"]) { justify-content: flex-end; }
        :host([viewport="${vp}"][alignment="start"]) .sheet { max-width: var(--w-top-sheet-start); border-right: 1px solid var(--color-border); }
        :host([viewport="${vp}"][alignment="center"]) .sheet { max-width: var(--w-top-sheet-center); border-left: 1px solid var(--color-border); border-right: 1px solid var(--color-border); }
        :host([viewport="${vp}"][alignment="end"]) .sheet { max-width: var(--w-top-sheet-end); border-left: 1px solid var(--color-border); }`).join('\n')}`,
    }),

    // ======================= navigation: screen-level widgets that exist in app/lib =======
    'x-feed-stream-degraded-chip': mk({
      name: 'FeedStreamDegradedChip', source: N + 'feed_pane_stage.dart#FeedStreamDegradedChip',
      summary: 'Tappable STREAM DEGRADED warn chip (NAV.md 4.4)',
      html: '<x-herdr-chip tone="warn" label="STREAM DEGRADED"></x-herdr-chip>',
      css: ':host { display: inline-flex; }',
    }),
    ...(() => {
      // status -> chip (tone, label) = toneForAgentStatus / shortStatusLabel in feed_presentation.dart
      const statusChips = `<x-herdr-chip class="s-idle" tone="neutral" label="IDL"></x-herdr-chip><x-herdr-chip class="s-working" tone="warn" label="RUN"></x-herdr-chip>
        <x-herdr-chip class="s-blocked" tone="danger" label="BLK"></x-herdr-chip><x-herdr-chip class="s-done" tone="ok" label="OK"></x-herdr-chip>`;
      const statusCss = `.sc x-herdr-chip { display: none; }
        :host([status="idle"]) .s-idle, :host([status="working"]) .s-working, :host([status="blocked"]) .s-blocked, :host([status="done"]) .s-done { display: inline-flex; }`;
      const STATUS = ['idle', 'working', 'blocked', 'done'];
      const GLYPH = ['none', 'claude', 'codex', 'agy', 'generic'];
      const nameBlock = `<div class="sc">${statusChips}</div><div class="nm"><x-herdr-agent-icon glyph="{{glyph}}"></x-herdr-agent-icon><span class="n">{{name}}</span><slot name="chips"></slot></div>
        <span class="dg"><x-feed-stream-degraded-chip></x-feed-stream-degraded-chip></span><div class="ac"><slot name="actions"></slot></div><div class="lc"><slot name="layout-control"></slot></div>`;
      const common = `.sc { flex: none; display: flex; align-items: center; margin-right: var(--space-6); }
        .nm { flex: 1 1 0; min-width: 0; display: flex; align-items: center; gap: var(--space-6); overflow: hidden; }
        x-herdr-agent-icon { display: none; }
        :host(:not([glyph="none"])) x-herdr-agent-icon { display: inline-block; }
        .n { flex: none; ${F('acc-name')} color: var(--color-fg); white-space: nowrap; }
        .dg { display: none; flex: none; margin-left: var(--space-6); }
        :host([degraded="true"]) .dg { display: inline-flex; }
        .ac { flex: none; display: flex; align-items: center; gap: var(--space-4); }
        ::slotted([slot="actions"]:first-child) { margin-left: var(--space-6); }
        ::slotted([slot="layout-control"]) { margin-left: var(--space-6); }
        .lc { flex: none; display: flex; align-items: center; }`;
      return {
        'x-feed-stage-header': mk({
          name: 'FeedStageHeader', source: N + 'feed_pane_stage.dart#FeedStageHeader',
          summary: 'Terminal stage header (.acc-hdr) of landscape split / tablet: status chip, glyph, name, metadata chips, actions, layout control',
          attrs: { variant: ['landscape-split', 'tablet-master-detail', 'tablet-dual'], status: STATUS, glyph: GLYPH, degraded: BOOL('false', 'true') }, props: ['name'],
          sample: '<x-herdr-chip slot="chips" tone="neutral" label="HOST" value="litua"></x-herdr-chip>',
          html: nameBlock,
          css: `:host { display: flex; align-items: center; flex: none; height: var(--h-tier1-portrait); padding: 0 var(--space-8); background: var(--color-surface-elevated); border-bottom: 1px solid var(--color-border); }
            :host([variant="landscape-split"]) { height: var(--h-tier1-landscape); }
            ${common}
            ${statusCss}`,
        }),
        'x-feed-accordion-header': mk({
          name: 'FeedAccordionHeader', source: N + 'feed_pane_stage.dart#FeedAccordionHeader',
          summary: 'Portrait .acc-hdr, 40dp: inline accordion (status dot, glyph, name, chips, open-fullscreen, fold); Fullscreen has no such header, the top bar is it',
          attrs: { tone: TONE_LIST, status: STATUS, glyph: GLYPH, degraded: BOOL('false', 'true'), 'open-fullscreen': BOOL('true', 'false') }, props: ['name'],
          sample: '<x-herdr-chip slot="chips" tone="neutral" label="HOST" value="litua"></x-herdr-chip>',
          html: `<span class="d"></span>${nameBlock}<span class="ex">⤢</span><span class="fold">▴</span>`,
          css: `:host { display: flex; align-items: center; flex: none; height: var(--h-tier1-portrait); padding: 0 var(--space-12) 0 var(--space-14); background: var(--color-surface); border-bottom: 1px solid var(--color-border); }
            :host([fullscreen="true"]) { padding: 0 var(--space-10); background: var(--color-surface-elevated); }
            ${common}
            .sc { display: none; }
            :host([fullscreen="true"]) .sc { display: flex; }
            .d { flex: none; width: var(--size-status-dot); height: var(--size-status-dot); margin-right: var(--space-6); }
            :host([fullscreen="true"]) .d { display: none; }
            ::slotted([slot="actions"]:first-child) { margin-left: var(--space-4); }
            .ex { flex: none; display: flex; align-items: center; justify-content: center; width: var(--w-expand-button); height: var(--h-tier1-portrait); margin-left: var(--space-4); ${F('acc-expand')} color: var(--color-accent); }
            :host([open-fullscreen="false"]) .ex, :host([fullscreen="true"]) .ex { display: none; }
            .fold { flex: none; width: var(--w-chevron); margin-left: var(--space-4); text-align: center; ${F('chevron')} color: var(--color-accent); }
            :host([fullscreen="true"]) .fold { display: none; }
            ${toneRules('tone', ' .d', 'background: @fg;')}
            ${statusCss}`,
        }),
      };
    })(),
    'x-feed-dual-swap-bar': mk({
      name: 'FeedDualSwapBar', source: N + 'feed_pane_stage.dart#FeedDualSwapBar',
      summary: 'Tablet dual-pane bottom strip, 32dp (26dp landscape): "SWAP RIGHT PANE (MAX 2):" then candidate buttons (default slot)',
      attrs: DENS,
      sample: '<x-feed-swap-candidate tone="ok" name="api"></x-feed-swap-candidate>',
      html: '<span class="t">SWAP RIGHT PANE (MAX 2):</span><div class="c"><slot></slot></div>',
      css: `:host { display: flex; align-items: center; flex: none; height: var(--h-tier2-portrait); padding: 0 var(--space-10); background: var(--color-surface); border-top: 1px solid var(--color-border); }
        :host([density="landscape"]) { height: var(--h-tier2-landscape); }
        .t { flex: none; ${F('swipe-strong')} color: var(--color-muted); white-space: nowrap; margin-right: var(--space-8); }
        .c { flex: 1 1 0; min-width: 0; display: flex; align-items: center; gap: var(--space-6); overflow-x: auto; scrollbar-width: none; }`,
    }),
    'x-feed-swap-candidate': mk({
      name: 'FeedDualSwapBar candidate', source: N + 'feed_pane_stage.dart#_SwapCandidateButton',
      summary: 'One swap candidate: 22dp bordered button with a status dot and the pane name',
      attrs: TONE_ATTR, props: ['name'], sample: '',
      html: '<span class="d"></span><span class="n">{{name}}</span>',
      css: `:host { display: flex; align-items: center; flex: none; height: var(--h-swap-candidate); padding: 0 var(--space-7); background: var(--color-surface-elevated);
          border: 1px solid var(--color-border-strong); border-radius: var(--radius-control-compact); }
        .d { flex: none; width: var(--size-status-dot); height: var(--size-status-dot); margin-right: var(--space-5); }
        .n { ${F('swap-candidate')} color: var(--color-fg); ${ELL} }
        ${toneRules('tone', ' .d', 'background: @fg;')}`,
    }),
  };

  window.KIT = {
    target: 'flutter',
    tokensSource: 'app/lib/src/design_system/herdr_theme.dart',
    newTokens: [],
    tokens,
    themes,
    base: `* { scrollbar-width: none; }
      body { margin: 0; min-height: 100vh; box-sizing: border-box; display: grid; place-items: center; padding: var(--space-16) var(--space-12);
        background: var(--color-bg); color: var(--color-fg); ${F('body')} }`,
    components,
  };
})();

// `new` entries: what a mockup drew that the codebase lacks yet, one block per spec that added it.
// The plan that builds one moves it into the entries above, with its `source`.
// NAV-P7
(() => {
  const K = window.KIT, C = K.components;
  const F = (n) => `font: var(--text-${n}); font-variant-ligatures: none;`;
  const ELL = 'overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0;';
  const RESET = ':host, *, *::before, *::after { box-sizing: border-box; }\n';
  const mk = (def) => Object.assign({}, def, { css: RESET + def.css });
  const N = 'app/lib/src/navigation/';
  const D = 'app/lib/src/design_system/';
  const newVals = (c, attr, vals) => { c.new = Object.assign({}, c.new, { [attr]: [...((c.new || {})[attr] || []), ...vals] }); };

  // ---- tokens: sizes and text styles the navigation screens hardcode (feed_shell_screen.dart, feed_pane_stage.dart) ----
  const tokens = {
    'h-inline-preview-max': '220px',
    'text-terminal': 'var(--font-weight-regular) var(--font-size-11-5)/1.4 var(--font-mono)',
    'text-terminal-meta': 'var(--font-weight-regular) var(--font-size-11)/1.35 var(--font-mono)',
    'text-telemetry-status': 'var(--font-weight-semibold) var(--font-size-10-5)/1 var(--font-mono)',
  };
  Object.assign(K.tokens, tokens);

  // ---- x-text: colored spans that continue the surrounding style (Text.rich), and the Inter 12.5 / 600 row title ----
  const TV = ['inherit-dim', 'inherit-accent', 'inherit-danger'];
  C['x-text'].attrs.variant.push(...TV);
  C['x-text'].css += `
    :host([variant="inherit-dim"]) { font: inherit; font-variant-ligatures: inherit; color: var(--color-muted); }
    :host([variant="inherit-accent"]) { font: inherit; font-variant-ligatures: inherit; color: var(--color-accent); }
    :host([variant="inherit-danger"]) { font: inherit; font-variant-ligatures: inherit; color: var(--color-danger); }`;

  Object.assign(C, {
    // The trailing chevron every caller builds inline: SizedBox(width: 14) + Text('▸' | '▾' | '›'), bold 13 mono.
    'x-row-chevron': mk({
      name: 'RowChevron', source: D + 'herdr_icons.dart#HerdrRowChevron',
      summary: 'Trailing chevron glyph of a row or bar (▸ direct navigation, ▾ expandable, › header): 14dp wide, repeated inline by each caller',
      attrs: { tone: ['neutral', 'accent'] }, props: ['glyph'], sample: '',
      html: '{{glyph}}',
      css: `:host { display: block; flex: none; width: var(--w-chevron); text-align: center; ${F('chevron')} color: var(--color-muted); }
        :host([tone="accent"]) { color: var(--color-accent); }`,
    }),

    // FeedPanePreviewBody: the NAV standalone terminal body (pane.read, 20 lines, plain text).
    'x-feed-pane-preview-body': mk({
      name: 'FeedPanePreviewBody', source: N + 'feed_pane_stage.dart#FeedPanePreviewBody',
      summary: 'pane.read preview: telemetry strip (pane.read · 20 lines · text, LIVE / SYNCING / STALE), optional error banner (slot "banner"), meta line and plain output; inline = isMultiOpen (no strip, 220dp cap)',
      attrs: { variant: ['standalone', 'inline'], host: ['live', 'syncing', 'stale'], 'has-banner': ['false', 'true'] }, props: ['meta', 'text'],
      sample: '',
      html: `<x-herdr-telemetry-bar class="tl"><span>pane.read · 20 lines · text</span><span slot="trailing" class="st"></span></x-herdr-telemetry-bar>
        <slot name="banner"></slot><div class="o"><div class="m">{{meta}}</div><div class="t">{{text}}</div></div>`,
      css: `:host { display: flex; flex-direction: column; flex: 1 1 0; min-height: 0; background: var(--color-bg); }
        :host([variant="inline"]) { flex: none; border-bottom: 1px solid var(--color-border); }
        :host([variant="inline"]) .tl { display: none; }
        .st { ${F('telemetry-status')} color: var(--color-muted); }
        .st::before { content: "LIVE"; }
        :host([host="syncing"]) .st::before { content: "SYNCING…"; }
        :host([host="stale"]) .st { color: var(--color-warn); }
        :host([host="stale"]) .st::before { content: "STALE"; }
        ::slotted([slot="banner"]) { flex: none; }
        .o { flex: 1 1 auto; min-height: 0; overflow-y: auto; scrollbar-width: none; padding: var(--space-10); background: var(--color-bg); }
        :host([variant="inline"]) .o { flex: none; max-height: var(--h-inline-preview-max); }
        :host([has-banner="true"]) .o { padding-top: 0; }
        .m { ${F('terminal-meta')} color: var(--color-muted); margin-bottom: var(--space-6); ${ELL} }
        .t { ${F('terminal')} color: var(--color-fg); white-space: pre-wrap; overflow-wrap: anywhere; }`,
    }),

    // FeedTombstoneAccordion: TERM-PANE-CLOSED.
    'x-feed-tombstone-accordion': mk({
      name: 'FeedTombstoneAccordion', source: N + 'feed_pane_stage.dart#FeedTombstoneAccordion',
      summary: 'TERM-PANE-CLOSED: 40dp CLOSED header, PANE CLOSED ON HOST banner, return card (return-action footer = the button moves to the pinned footer bar, nav-change)',
      attrs: { glyph: ['none', 'claude', 'codex', 'agy', 'generic'], 'return-action': ['card', 'footer'] }, props: ['name', 'return-target', 'return-label'],
      sample: '',
      html: `<div class="h"><x-herdr-chip tone="neutral" label="CLOSED"></x-herdr-chip><x-herdr-agent-icon glyph="{{glyph}}"></x-herdr-agent-icon><span class="n">{{name}}</span></div>
        <x-herdr-banner inset="12" tone="warn" title="PANE CLOSED ON HOST" message="Targeted pane stream closed cleanly. Input disabled."></x-herdr-banner>
        <div class="p"><x-herdr-card variant="muted"><div class="t">{{name}} exited and closed</div><div class="s s1">Return to {{return-target}} to inspect active sessions.</div><div class="s s2">Return to the live {{return-target}} list.</div>
        <x-herdr-primary-button class="b" density="landscape" label="{{return-label}}"></x-herdr-primary-button></x-herdr-card></div>`,
      css: `:host { display: flex; flex-direction: column; align-items: stretch; }
        .h { display: flex; align-items: center; gap: var(--space-6); height: var(--h-tier1-portrait); padding: 0 var(--space-10); background: var(--color-surface-elevated); border-bottom: 1px solid var(--color-border); }
        :host([glyph="none"]) x-herdr-agent-icon { display: none; }
        .n { flex: 1 1 0; ${F('acc-name')} color: var(--color-fg); ${ELL} }
        .p { padding: 0 var(--space-12) var(--space-12); }
        .t { ${F('mono-body')} font-weight: var(--font-weight-bold); color: var(--color-fg); }
        .s { ${F('body-sm')} font-size: var(--font-size-s); color: var(--color-muted); margin: var(--space-6) 0 var(--space-10); }
        .s2 { display: none; }
        :host([return-action="footer"]) .s1, :host([return-action="footer"]) .b { display: none; }
        :host([return-action="footer"]) .s2 { display: block; }`,
    }),

  });
})();

  // ==== nav-change: the owner's redesign (branch docs/nav-change): 2-popover top bar and title-only bars ====
  // No Dart widget renders these yet; everything below is `new`.
(() => {
  const K = window.KIT, C = K.components;
  const F = (n) => `font: var(--text-${n}); font-variant-ligatures: none;`;
  const ELL = 'overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0;';
  const RESET = ':host, *, *::before, *::after { box-sizing: border-box; }\n';
  const mk = (def) => Object.assign({}, def, { css: RESET + def.css });
  const D = 'app/lib/src/design_system/';
  const TONE_LIST = ['neutral', 'ok', 'warn', 'danger', 'accent'];
  const DENS = { density: ['portrait', 'landscape'] };
  const tokens = {
    'w-popover-max': '164px', 'ls-bar-title': '0.46px', 'w-bar-title-inset': '88px', 'w-bar-title-inset-landscape': '220px',
    'text-bar-title': 'var(--font-weight-bold) var(--font-size-11-5)/1 var(--font-mono)',
  };
  Object.assign(K.tokens, tokens);

  // x-text bar-title: the screen title, plain and centered on the bar's full width (Flutter AppBar centerTitle), ellipsized between the back cell and the trailing cells. Needs the top bar to be positioned (below).
  C['x-text'].attrs.variant.push('bar-title');
  C['x-text'].css += `
    :host([variant="bar-title"]) { ${F('bar-title')} letter-spacing: var(--ls-bar-title); color: var(--color-fg); position: absolute; top: 0; left: var(--w-bar-title-inset); right: var(--w-bar-title-inset); display: block; text-align: center; line-height: var(--h-tier1-portrait); pointer-events: none; ${ELL} }`;

  // Header model (NAV.md 4.1): [back] [popover tabs...] [trailing], with the screen title centered on the bar's full width
  // (not a cell; the workspace title shifts only as far as uneven cells require). A popover trigger is the only tab: closed = plain cell, open = joined to its sheet (sheet header
  // background, no bottom rule). No caret on any cell. The back cell is a chevron only.
  Object.assign(K.tokens, { 'w-back-button': '40px', 'w-back-button-landscape': '32px' });

  // Banners are never full-bleed: one rule, margin = the screen gutter on every side (inset="12" content, inset="8" feed).
  // The element before or after the banner drops its own padding on that side (the content after it starts at 0).
  C['x-herdr-banner'].attrs = Object.assign({}, C['x-herdr-banner'].attrs, { inset: ['none', '12', '8'] });
  C['x-herdr-banner'].css += `
    :host([inset="12"]) { margin: var(--space-12); }
    :host([inset="8"]) { margin: var(--space-8); }`;

  // The top bar positions its centered title; the title is no cell, so it carries no cell rule.
  C['x-herdr-top-bar'].css += `
    :host { position: relative; }
    ::slotted(x-text[variant="bar-title"][slot="leading"]:last-child), ::slotted(x-herdr-pane-title[slot="leading"]:last-child) { border-right: 0; }`;

  Object.assign(C, {
    'x-herdr-back-button': mk({
      name: 'HerdrBackButton', source: D + 'herdr_buttons.dart#HerdrBackButton',
      summary: 'Top bar back cell, always the first one: a chevron_left only (two strokes, no label), square, Tier 1 height, right rule.',
      attrs: DENS, sample: '',
      html: '<span class="c"></span>',
      css: `:host { display: flex; align-items: center; justify-content: center; align-self: stretch; flex: none; width: var(--w-back-button); background: transparent; color: var(--color-fg);
          border-right: 1px solid var(--color-border); }
        :host([density="landscape"]) { width: var(--w-back-button-landscape); }`,
    }),
    'x-herdr-popover-button': mk({
      name: 'HerdrPopoverButton', source: D + 'herdr_buttons.dart#HerdrPopoverButton',
      summary: 'Top bar popover trigger (ALL HOSTS, AGENTS (4), !2): mono label, no caret; open = a tab joined to its sheet (sheet header background, no bottom rule).',
      attrs: { density: ['portrait', 'landscape'], open: ['false', 'true'], tone: ['none', 'danger'] }, props: ['label'], sample: '',
      html: '<span class="t">{{label}}</span>',
      css: `:host { display: flex; align-items: center; justify-content: center; align-self: stretch; flex: none; max-width: var(--w-popover-max); min-width: var(--w-topbar-cell-min); padding: 0 var(--space-10); background: transparent; color: var(--color-fg);
          border-left: 1px solid transparent; border-right: 1px solid var(--color-border); }
        :host([slot="trailing"]) { border-right-color: transparent; }
        :host([density="landscape"]) { padding: 0 var(--space-8); }
        .t { ${F('cell')} line-height: 1.5; color: inherit; ${ELL} }
        :host([tone="danger"]) { background: var(--color-danger-bg); color: var(--color-danger); }
        :host([open="true"]) { background: var(--color-surface-elevated); margin-bottom: -1px; padding-bottom: 1px; border-left-color: var(--color-border-strong); border-right-color: var(--color-border-strong); }`,
    }),
    'x-herdr-pane-title': mk({
      name: 'HerdrPaneTitle', source: D + 'herdr_scaffold.dart#HerdrPaneTitle',
      summary: 'Centered title of a pane screen (like x-text bar-title, no cell): optional status dot + label (1:api) or a slot of chips (landscape pane summary)',
      attrs: { density: ['portrait', 'landscape'], 'dot-tone': ['none', ...TONE_LIST] }, props: ['label'], sample: '',
      html: '<span class="d"></span><span class="t">{{label}}</span><slot></slot>',
      css: `:host { position: absolute; top: 0; bottom: 1px; left: var(--w-bar-title-inset); right: var(--w-bar-title-inset); display: flex; align-items: center; justify-content: center; gap: var(--space-5); overflow: hidden; color: var(--color-fg); pointer-events: none; }
        :host([density="landscape"]) { left: var(--w-bar-title-inset-landscape); right: var(--w-bar-title-inset-landscape); }
        .t { ${F('bar-title')} letter-spacing: var(--ls-bar-title); line-height: 1.5; ${ELL} }
        .t:empty { display: none; }
        .d { display: none; flex: none; width: var(--size-status-dot); height: var(--size-status-dot); }
        :host(:not([dot-tone="none"])) .d { display: block; }
        ${TONE_LIST.map((t) => `:host([dot-tone="${t}"]) .d { background: var(--color-${t === 'neutral' ? 'muted' : t}); }`).join('\n        ')}`,
    }),
  });
})();
// end NAV-P7

// new: TRM
(() => {
  const K = window.KIT;
  const F = (n) => `font: var(--text-${n}); font-variant-ligatures: none;`;
  const ELL = 'overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0;';
  const RESET = ':host, *, *::before, *::after { box-sizing: border-box; }\n';
  const mk = (def) => Object.assign({}, def, { css: RESET + def.css });
  const DENS = { density: ['portrait', 'landscape'] };
  const BOOL = (a, b) => [a, b];
  const IND = ['1', '2', '3', '4', '5', '6', '7', '8'];
  const ANSI = ['black', 'red', 'green', 'yellow', 'blue', 'magenta', 'cyan', 'white',
    'bright-black', 'bright-red', 'bright-green', 'bright-yellow', 'bright-blue', 'bright-magenta', 'bright-cyan', 'bright-white'];

  // ---- tokens (TRM.md 2.2 HerdrAnsiPalette on HerdrThemeTokens, 3.3 / 4.3 / 4.5 sizes) ----------
  const tokens = {
    'h-composer-lines-2': '29px', 'h-composer-lines-4': '58px',
    'h-terminal-inline-max': '220px', 'w-term-cell': '1ch', 'h-reply-strip-portrait': '36px', 'h-reply-strip-landscape': '30px',
    'h-keys-drawer-portrait': '36px', 'h-keys-drawer-landscape': '30px',     'w-reply-lead-min': '38px', 'h-composer-portrait': '46px', 'h-composer-landscape': '36px',
    'h-composer-control-portrait': '36px', 'h-composer-control-landscape': '28px', 'w-send-min': '52px', 'h-tail-chip': '26px',
    'w-rail-landscape': '250px', 'w-rail-tablet': '340px',
    'text-term-raw': 'var(--font-weight-regular) var(--font-size-11)/1.32 var(--font-mono)',
    'text-composer-input': 'var(--font-weight-regular) var(--font-size-11-5)/1.3 var(--font-mono)',
    'text-terminal-chip': 'var(--font-weight-bold) var(--font-size-10-5)/1 var(--font-mono)',
  };
  Object.assign(K.tokens, tokens);
  K.newTokens = [...(K.newTokens || []), ...Object.keys(tokens)];

  const paletteRules = ANSI.map((n, i) => `:host([fg="${n}"]) { --run-fg: var(--color-ansi-pal-${i}); }
        :host([bg="${n}"]) { --run-bg: var(--color-ansi-pal-${i}); }`).join('\n');

  Object.assign(K.components, {
    // ---- the terminal viewport (TRM.md 3.2 / 3.3): SelectionArea + Text.rich in scroll views -----
    'x-terminal-view': mk({
      name: 'TerminalViewport', source: 'app/lib/src/terminal/terminal_viewport.dart#TerminalViewport',
      summary: 'Pane output: monospace lines in a scroll view, readable (wrapped) or RAW (no wrap, 2D pan); header slot scrolls with the text, overlay slot floats',
      attrs: { mode: ['readable', 'raw'], height: ['fill', 'inline'], body: ['ansi'], anchor: ['bottom'] },
      sample: '<x-ansi-line><x-ansi-span fg="green">$ cargo test</x-ansi-span></x-ansi-line>',
      html: '<div class="s"><slot name="header"></slot><div class="c"><slot></slot></div></div><slot name="overlay"></slot>',
      css: `:host { display: flex; flex-direction: column; flex: 1 1 0; min-width: 0; min-height: 0; position: relative; overflow: hidden; background: var(--color-ansi-bg); }
        :host([height="inline"]) { flex: none; max-height: var(--h-terminal-inline-max); border-bottom: 1px solid var(--color-border); }
        .s { flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; align-items: stretch; overflow-x: hidden; overflow-y: auto; scrollbar-width: none; }
        ::slotted([slot="header"]) { flex: none; }
        :host([height="inline"]) .s { overflow: hidden; }
        :host([anchor="bottom"]) .s { justify-content: safe flex-end; }
        .c { flex: none; padding: var(--space-8) var(--space-10); ${F('term-raw')} color: var(--color-ansi-fg); white-space: normal; }
        ::slotted(x-ansi-line) { white-space: pre-wrap; overflow-wrap: anywhere; }
        ::slotted(x-ansi-line[wrap="cut"]) { white-space: pre; overflow: hidden; }
        :host([mode="raw"]:not([height="inline"])) .s { overflow-x: auto; }
        :host([mode="raw"]) .c { ${F('term-raw')} min-width: max-content; }
        :host([mode="raw"]) ::slotted(x-ansi-line) { white-space: pre; overflow-wrap: normal; }`,
    }),
    'x-ansi-line': mk({
      name: 'AnsiLine', source: 'app/lib/src/terminal/terminal_viewport.dart#AnsiLine',
      summary: 'One visual row of ANSI spans. An empty row keeps its height.',
      attrs: { indent: ['0', ...IND], wrap: ['soft', 'cut'] },
      sample: '<x-ansi-span fg="cyan">$ cargo test</x-ansi-span>',
      html: '<slot></slot>&#8203;',
      css: `:host { display: block; }
        ${IND.map((n) => `:host([indent="${n}"]) { padding-left: calc(var(--w-term-cell) * ${n}); text-indent: calc(var(--w-term-cell) * -${n}); }`).join('\n')}`,
    }),
    'x-ansi-span': mk({
      name: 'AnsiSpan', source: 'app/lib/src/design_system/herdr_terminal.dart#AnsiSpan',
      summary: 'An ANSI run with resolved foreground and background, rendition attributes, and optional link.',
      attrs: { fg: ['default', ...ANSI], bg: ['none', ...ANSI], bold: BOOL('false', 'true'), dim: BOOL('false', 'true'), inverse: BOOL('false', 'true'), link: BOOL('false', 'true'), selected: BOOL('false', 'true') },
      sample: 'text',
      html: '<slot></slot>',
      css: `:host { --run-fg: var(--color-ansi-fg); --run-bg: var(--color-ansi-bg);
          --effective-fg: var(--run-fg); --effective-bg: var(--run-bg);
          --text-fg: var(--effective-fg); --display-fg: var(--text-fg); display: inline; color: var(--display-fg); background: var(--effective-bg); }
        ${paletteRules}
        :host([inverse="true"]) { --effective-fg: var(--run-bg); --effective-bg: var(--run-fg); }
        :host([dim="true"]) { --display-fg: color-mix(in srgb, var(--text-fg) 40%, var(--effective-bg) 60%); }
        :host([bold="true"]) { font-weight: var(--font-weight-bold); }
        :host([link="true"]) { --text-fg: var(--color-ansi-link); text-decoration: underline; text-underline-offset: var(--space-2); }
        :host([selected="true"]) { background: var(--color-ansi-sel); }`,
    }),
    'x-terminal-tail-chip': mk({
      name: 'TerminalTailChip', source: 'app/lib/src/design_system/herdr_terminal.dart#TerminalTailChip',
      summary: 'Floating bottom-right "BOTTOM" chip with a down arrow icon shown while the tail-lock is paused, with a NEW badge when the revision advanced',
      attrs: { 'new-output': BOOL('false', 'true') },
      html: '<x-herdr-icon name="arrow-down"></x-herdr-icon><span>BOTTOM</span><span class="n">NEW</span>',
      css: `:host { position: absolute; right: var(--space-10); bottom: var(--space-10); display: inline-flex; align-items: center; gap: var(--space-6);
          height: var(--h-tail-chip); padding: 0 var(--space-9); background: var(--color-surface-elevated); border: 1px solid var(--color-accent); color: var(--color-fg); ${F('terminal-chip')} }
        .n { display: none; padding: 0 var(--space-4); background: var(--color-accent); color: var(--color-accent-fg); font: var(--text-chip-label); line-height: 1; }
        :host([new-output="true"]) .n { display: inline-block; }`,
    }),

    // ---- NAV's meta line, kept as chrome above the terminal body (TRM.md 1) ----
    'x-terminal-meta-line': mk({
      name: 'TerminalMetaLine', source: 'app/lib/src/design_system/herdr_terminal.dart#TerminalMetaLine',
      summary: 'The meta line of the pane body (cwd, chips, rev) ending with the sync state · LIVE / · SYNCING… / · STALE / · STREAM DEGRADED: NAV chrome above the dark terminal body, in the app theme',
      attrs: { host: ['live', 'syncing', 'stale', 'degraded', 'none'] }, props: ['meta'], sample: '',
      html: '<span class="t">{{meta}}</span><span class="s"></span>',
      css: `:host { display: flex; flex: none; gap: var(--space-6); padding: var(--space-6) var(--space-10); background: var(--color-bg); border-bottom: 1px solid var(--color-border); ${F('terminal-meta')} color: var(--color-muted); }
        .t { flex: 0 1 auto; ${ELL} }
        .s { flex: none; color: var(--color-ok); }
        .s::before { content: "· LIVE"; }
        :host([host="syncing"]) .s, :host([host="stale"]) .s, :host([host="degraded"]) .s { color: var(--color-warn); }
        :host([host="none"]) .s { display: none; }
        :host([host="syncing"]) .s::before { content: "· SYNCING…"; }
        :host([host="stale"]) .s::before { content: "· STALE"; }
        :host([host="degraded"]) .s::before { content: "· STREAM DEGRADED"; }`,
    }),

    // ---- the input dock (TRM.md 4.2 / 4.3) -------------------------------------------------------
    'x-terminal-composer': mk({
      name: 'TerminalComposerBar', source: 'app/lib/src/design_system/herdr_terminal_input.dart#TerminalComposerBar',
      summary: 'Composer bar with hidden mic slot, growing draft field and SEND; 46dp (36dp landscape), disabled = dashed',
      attrs: { ...DENS, keys: ['closed', 'open'], 'enter-mode': ['send', 'no-enter'], field: ['multi', 'scroll', 'scroll-2', 'readonly'], send: ['disabled', 'enabled', 'sending'], enabled: BOOL('true', 'false') }, props: ['placeholder', 'draft'],
      sample: '',
      html: '<div class="k"><span>KEYS</span><span class="kr"><x-herdr-icon name="chevron-right" ></x-herdr-icon></span><span class="kd"><x-herdr-icon name="chevron-down" ></x-herdr-icon></span></div><div class="box"><div class="in"><span class="dr">{{draft}}</span><span class="ph">{{placeholder}}</span></div><div class="m"><span class="no">NO</span><x-herdr-icon name="keyboard-return" ></x-herdr-icon></div></div><div class="s"></div>',
      css: `:host { display: flex; align-items: center; flex: none; gap: var(--space-5); min-height: var(--h-composer-portrait); padding: var(--space-5) var(--space-8);
          background: var(--color-surface-elevated); border-top: 1px solid var(--color-border); }
        :host([density="landscape"]) { min-height: var(--h-composer-landscape); padding: var(--space-4) var(--space-8); }
        .k, .s { flex: none; display: flex; align-items: center; justify-content: center; height: var(--h-composer-control-portrait); padding: 0 var(--space-10);
          background: var(--color-surface-elevated); color: var(--color-fg); border: 1px solid var(--color-accent); ${F('button-compact')} }
        .k, .m { display: none; }
        /* The NAV mockup's earlier composer opts into its controls with keys=. */
        :host([keys]) .k { display: flex; gap: var(--space-4); }
        .kd, .no { display: none; } .kr { display: flex; } .kr, .kd { position: relative; top: calc(var(--space-2) * -0.75); }
        :host([keys="open"]) .kr { display: none; } :host([keys="open"]) .kd { display: flex; }
        :host([keys="open"]) .k { background: var(--color-accent); color: var(--color-accent-fg); }
        :host([enter-mode="no-enter"]) .no { display: inline; }
        .s { min-width: var(--w-send-min); background: var(--color-surface-elevated); color: var(--color-muted); border-color: var(--color-border-strong); }
        .s::after { content: "SEND"; }
        :host([send="enabled"]) .s, :host([send="sending"]) .s { background: var(--color-accent); color: var(--color-accent-fg); border-color: var(--color-accent); }
        :host([send="sending"]) .s::after { content: "…"; }
        .box { flex: 1 1 0; min-width: 0; display: flex; align-items: center; min-height: var(--h-composer-control-portrait); padding-left: var(--space-8);
          background: var(--color-bg); border: 1px solid var(--color-border-strong); }
        .in { flex: 1 1 0; min-width: 0; ${F('composer-input')} color: var(--color-fg); ${ELL} }
        .ph { color: var(--color-muted); }
        .dr:empty { display: none; }
        .dr:not(:empty) + .ph { display: none; }
        :host([keys]) .m { flex: none; align-self: stretch; display: flex; align-items: center; justify-content: center;
          gap: var(--space-2); min-width: var(--h-composer-control-portrait); padding: 0 var(--space-7);
          background: var(--color-acc-bg); color: var(--color-accent); border-left: 1px solid var(--color-border); ${F('terminal-chip')} }
        :host([keys][density="landscape"]) .m { min-width: var(--h-composer-control-landscape); }
        :host([keys][enter-mode="no-enter"]) .m, :host([keys][enabled="false"]) .m { background: var(--color-neutral-bg); color: var(--color-muted); }
        :host([enabled="false"]) .k { color: var(--color-muted); border: 1px dashed var(--color-border-strong); }
        :host([enabled="false"]) .box { background: var(--color-surface-elevated); border: 1px dashed var(--color-border-strong); }
        :host([enabled="false"]) .s { border: 1px dashed var(--color-border-strong); background: var(--color-surface-elevated); color: var(--color-muted); }
        :host([density="landscape"]) .k, :host([density="landscape"]) .s { height: var(--h-composer-control-landscape); padding: 0 var(--space-8); }
        :host([density="landscape"]) .box { min-height: var(--h-composer-control-landscape); }
          :host([field]) { align-items: flex-end; }
          :host([field]) .box { align-items: flex-start; padding-top: var(--space-8); padding-bottom: var(--space-8); }
          :host([field]) .in { white-space: normal; overflow-wrap: anywhere; text-overflow: clip; }
          :host([field="scroll"]) .in, :host([field="scroll-2"]) .in { display: flex; flex-direction: column; justify-content: flex-end; overflow: hidden; }
          :host([field="scroll"]) .in { height: var(--h-composer-lines-4); }
          :host([field="scroll-2"]) .in { height: var(--h-composer-lines-2); }
          :host([field="readonly"]) .box { background: var(--color-surface-elevated); border: 1px dashed var(--color-border-strong); }
          :host([field="readonly"]) .in { color: var(--color-muted); }`,
    }),

    // ---- layout of the landscape / tablet stages (NAV.md 4.2 / 4.3) ------------------------------
    'x-feed-split-rail': mk({
      name: 'FeedSplitRail', source: 'new',
      summary: 'The fixed-width rail column of the landscape split (250dp) and tablet master-detail (340dp): entity switch bar over the scrolling workspace cards',
      attrs: { viewport: ['landscape', 'tablet'] },
      sample: '<x-text>Rail</x-text>',
      html: '<slot></slot>',
      css: `:host { display: flex; flex-direction: column; align-items: stretch; flex: none; width: var(--w-rail-landscape); min-height: 0; background: var(--color-bg); border-right: 1px solid var(--color-border); }
        :host([viewport="tablet"]) { width: var(--w-rail-tablet); }`,
    }),
    'x-feed-pane-column': mk({
      name: 'FeedPaneColumn', source: 'new',
      summary: 'One stage column of a split (the stage beside the rail, or a half of the dual panes): header, terminal and dock stacked; rule = a 1px divider on its start edge',
      attrs: { rule: ['none', 'start'] },
      sample: '<x-text>Pane</x-text>',
      html: '<slot></slot>',
      css: `:host { display: flex; flex-direction: column; align-items: stretch; flex: 1 1 0; min-width: 0; min-height: 0; overflow: hidden; background: var(--color-bg); }
        :host([rule="start"]) { border-left: 1px solid var(--color-border); }`,
    }),
  });

  // new variants of existing entries
  const row = K.components['x-herdr-cli-row'];
  row.attrs.enabled = ['true', 'false'];
  row.new = Object.assign(row.new || {}, { enabled: ['false'] });
  row.css += '\n:host([enabled="false"]) .n { color: var(--color-muted); }';
  const cand = K.components['x-feed-swap-candidate'];
  cand.attrs.current = ['false', 'true'];
  cand.new = Object.assign(cand.new || {}, { current: ['true'] });
  cand.css += '\n:host([current="true"]) { background: var(--color-acc-on-elevated); border-color: var(--color-accent); }';
})();
// end TRM

// NAV-P7 full-height feed sheets (owner decision 2026-12-08): the sheet hangs from its open tab to the bottom of the screen, its body scrolls,
// and its footer is the scaffold's own HerdrFooterBar (slot "bottom"). The scrim is hidden by the sheet; the bottom accent rule is dropped.
(() => {
  const T = window.KIT.components['x-herdr-top-sheet'];
  T.attrs = { ...T.attrs, 'full-height': ['false', 'true'] };
  T.css += `
    :host([full-height="true"]) { flex: 1 1 0; min-height: 0; align-self: stretch; }
    :host([full-height="true"]) .sheet { max-height: none; height: 100%; }
    :host([full-height="true"]) .rule { display: none; }`;
})();
// end NAV-P7 full-height feed sheets

// NAV-P7 fullscreen terminal chrome (owner decision 2026-12-08): ONE Tier 1 header whose title is the agent / shell itself (dot + glyph + name,
// host · workspace under it), an agent switcher pinned at the bottom, and the pane.read state folded into the meta line (no telemetry strip).
(() => {
  const D = 'app/lib/src/design_system/';
  const K = window.KIT;
  const F = (n) => `font: var(--text-${n}); font-variant-ligatures: none;`;
  const ELL = 'overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0;';
  const RESET = ':host, *, *::before, *::after { box-sizing: border-box; }\n';
  const TONES = ['neutral', 'ok', 'warn', 'danger', 'accent'];
  const mk = (def) => Object.assign({}, def, { css: RESET + def.css });
  Object.assign(K.components, {
    'x-herdr-terminal-title': mk({
      name: 'HerdrTerminalTitle', source: D + 'herdr_scaffold.dart#HerdrTerminalTitle',
      summary: 'Centered title of a fullscreen terminal header: status dot (tone) + agent glyph + name, with a one-line host · workspace subtitle; both ellipsized. Goes in the top bar middle slot.',
      attrs: { tone: TONES, glyph: ['none', 'claude', 'codex', 'agy', 'generic'], balance: ['false', 'true'] }, props: ['name', 'subtitle'], sample: '',
      html: '<div class="r"><span class="d"></span><x-herdr-agent-icon glyph="{{glyph}}"></x-herdr-agent-icon><span class="n">{{name}}</span></div><div class="s">{{subtitle}}</div>',
      css: `:host { display: flex; flex-direction: column; align-items: center; justify-content: center; flex: 1 1 0; min-width: 0; padding: 0 var(--space-8); color: var(--color-fg); pointer-events: none; }
        :host([balance="true"]) { padding-left: calc(var(--space-8) + var(--w-back-button)); }
        .r { display: flex; align-items: center; justify-content: center; gap: var(--space-6); max-width: 100%; min-width: 0; }
        .n { ${F('bar-title')} line-height: 1.25; letter-spacing: var(--ls-bar-title); ${ELL} }
        .s { ${F('subtitle')} line-height: 1.25; max-width: 100%; text-align: center; color: var(--color-muted); ${ELL} }
        .s:empty { display: none; }
        .d { flex: none; width: var(--size-status-dot); height: var(--size-status-dot); }
        :host(:not([glyph="none"])) x-herdr-agent-icon { display: inline-block; color: var(--color-fg); }
        :host([glyph="none"]) x-herdr-agent-icon { display: none; }
        ${TONES.map((t) => `:host([tone="${t}"]) .d { background: var(--color-${t === 'neutral' ? 'muted' : t}); }`).join('\n        ')}`,
    }),
    'x-feed-agent-switcher': mk({
      name: 'FeedAgentSwitcher', source: 'app/lib/src/navigation/feed_agent_switcher.dart#FeedAgentSwitcher',
      summary: 'Bottom Tier 1 bar of a fullscreen terminal: ‹ previous name | AGENT n/N (SHELL n/N) | next name ›. Names ellipsized, the whole halves are tappable, the centre is a position counter only.',
      props: ['previous-name', 'next-name', 'label', 'previous-goto', 'next-goto', 'center-goto'], sample: '',
      html: '<div class="s l" data-goto="{{previous-goto}}"><span class="a">‹</span><span class="nm">{{previous-name}}</span></div><div class="c" data-goto="{{center-goto}}">{{label}}</div><div class="s r" data-goto="{{next-goto}}"><span class="nm">{{next-name}}</span><span class="a">›</span></div>',
      css: `:host { display: grid; grid-template-columns: 1fr auto 1fr; align-items: stretch; flex: none; height: var(--h-tier1-portrait); background: var(--color-surface); border-top: 1px solid var(--color-border); color: var(--color-fg); }
        .s { min-width: 0; display: flex; align-items: center; gap: var(--space-6); padding: 0 var(--space-12); }
        .r { justify-content: flex-end; }
        .a { flex: none; display: flex; align-items: center; justify-content: center; width: var(--size-icon-s); height: var(--size-icon-s); ${F('swipe-arrow')} line-height: 1; }
        .nm { flex: 0 1 auto; line-height: 1.25; ${F('mono-body')} ${ELL} }
        .c { display: flex; align-items: center; justify-content: center; padding: 0 var(--space-12); border-left: 1px solid var(--color-border); border-right: 1px solid var(--color-border); ${F('section-title')} letter-spacing: var(--ls-cue); white-space: nowrap; }`,
    }),
  });
  // preview body: the pane.read state joins the meta line (status-line="meta"); the telemetry strip is hidden. Default stays the strip.
  const P = K.components['x-feed-pane-preview-body'];
  P.attrs = { ...P.attrs, 'status-line': ['telemetry', 'meta'], host: [...P.attrs.host, 'degraded'] };
  P.props = [...(P.props || []), 'retry-goto'];
  P.new = Object.assign({}, P.new, { 'status-line': ['meta'], host: ['degraded'], 'retry-goto': ['a state id'] }); // the codebase has none of these yet
  P.html = P.html.replace('<div class="m">{{meta}}</div>', '<div class="m" data-goto="{{retry-goto}}"><span class="mt">{{meta}}</span><span class="ms"></span></div>');
  P.css += `
    .ms { display: none; }
    :host([status-line="meta"]) .tl { display: none; }
    :host([status-line="meta"]) .m { display: flex; gap: var(--space-6); }
    :host([status-line="meta"]) .mt { flex: 0 1 auto; ${ELL} }
    :host([status-line="meta"]) .ms { display: inline; flex: none; color: var(--color-ok); }
    :host([status-line="meta"]) .ms::before { content: "· LIVE"; }
    :host([status-line="meta"][host="syncing"]) .ms { color: var(--color-warn); }
    :host([status-line="meta"][host="syncing"]) .ms::before { content: "· SYNCING…"; }
    :host([status-line="meta"][host="stale"]) .ms { color: var(--color-warn); }
    :host([status-line="meta"][host="stale"]) .ms::before { content: "· STALE"; }
    :host([status-line="meta"][host="degraded"]) .ms { color: var(--color-warn); }
    :host([status-line="meta"][host="degraded"]) .ms::before { content: "· STREAM DEGRADED"; }
    :host([host="degraded"]) .m { cursor: pointer; }`;
  // tombstone: the CLOSED header bar goes (the terminal header carries the name); default stays
  const T = K.components['x-feed-tombstone-accordion'];
  T.attrs = { ...T.attrs, header: ['bar', 'none'] };
  T.css += '\n:host([header="none"]) .h { display: none; }';
})();
// end NAV-P7 fullscreen terminal chrome

// NAV-P7 icons (owner decision 2026-12-08): EVERY icon is drawn by x-herdr-icon (Icon(Icons.x, size:)), never a font glyph. 2dp stroked
// shapes centred in their box. size s = size-icon-s (16dp) is every icon and the default; size l = size-icon-l (20dp) is the back chevron only.
// The viewer's Lint rejects font-character icons, any font size outside S/M/L, and any icon size outside S/L (L only in the back button).
(() => {
  const D = 'app/lib/src/design_system/';
  const K = window.KIT, C = K.components;
  const RESET = ':host, *, *::before, *::after { box-sizing: border-box; }\n';
  const SHAPES = { 'chevron-right': 'M7 3.5L13.5 10L7 16.5', 'chevron-left': 'M13 3.5L6.5 10L13 16.5', 'chevron-down': 'M3.5 7L10 13.5L16.5 7', 'chevron-up': 'M3.5 13L10 6.5L16.5 13',
    'open-in-full': 'M12 3H17V8M17 3L11 9M8 17H3V12M3 17L9 11', 'close': 'M4.5 4.5L15.5 15.5M15.5 4.5L4.5 15.5', 'check': 'M3.5 10.5L8 15L16.5 5.5',
    'arrow-right': 'M3.5 10H16M11 4.5L16.5 10L11 15.5', 'arrow-left': 'M16.5 10H4M9 4.5L3.5 10L9 15.5', 'arrow-up': 'M10 16.5V4M4.5 9L10 3.5L15.5 9', 'arrow-down': 'M10 3.5V16M4.5 11L10 16.5L15.5 11',
    'raw': 'M3.5 4.5H16.5V15.5H3.5Z M6.5 8L9.5 10.5L6.5 13 M11 13H13.5',
    'keyboard-return': 'M16.5 4V10.5H5M9 6.5L4.5 10.5L9 14.5',
    'more-vert': '<circle cx="10" cy="4.5" r="1.8"/><circle cx="10" cy="10" r="1.8"/><circle cx="10" cy="15.5" r="1.8"/>' };
  const TONES = ['inherit', 'fg', 'muted', 'accent', 'danger', 'warn', 'ok'];
  C['x-herdr-icon'] = {
    name: 'HerdrIcon', source: D + 'herdr_icons.dart#HerdrIcon',
    summary: 'The one icon: a drawn 2dp stroked shape (Icon(Icons.x, size:)) in currentColor or a tone. size s = 16dp (every icon, the default), l = 20dp (the back chevron only); both read as a ~1.8dp stroke. Unknown name draws nothing.',
    attrs: { name: ['chevron-right', 'chevron-left', 'chevron-up', 'chevron-down', 'open-in-full', 'close', 'check', 'arrow-right', 'arrow-left', 'arrow-up', 'arrow-down', 'keyboard-return', 'more-vert', 'raw'], size: ['s', 'l'], tone: TONES }, sample: '',
    html: Object.entries(SHAPES).map(([n, d]) => `<svg class="${n}" viewBox="0 0 20 20">${d.startsWith('<') ? d : `<path d="${d}"/>`}</svg>`).join(''),
    css: RESET + `:host { display: inline-flex; flex: none; width: var(--size-icon-s); height: var(--size-icon-s); line-height: 0; color: inherit; }
      :host([size="l"]) { width: var(--size-icon-l); height: var(--size-icon-l); }
      :host([size="l"]) svg { stroke-width: 2; }
      svg { display: none; width: 100%; height: 100%; fill: none; stroke: currentColor; stroke-width: 2.2; stroke-linecap: round; stroke-linejoin: round; }
      ${Object.keys(SHAPES).map((n) => `:host([name="${n}"]) .${n}`).join(', ')} { display: block; }
      ${TONES.filter((t) => t !== 'inherit').map((t) => `:host([tone="${t}"]) { color: var(--color-${t}); }`).join('\n      ')}`,
  };
  const I = (n, s) => `<x-herdr-icon name="${n}"${s ? ` size="${s}"` : ''}></x-herdr-icon>`;
  const patch = (tag, from, to, css) => {
    const c = C[tag]; if (!c) throw new Error('icons: no ' + tag);
    if (!c.html.includes(from)) throw new Error('icons: ' + tag + ' lacks ' + from);
    c.html = c.html.replace(from, to); if (css) c.css += '\n' + css;
  };
  // x-row-chevron: the name replaces the glyph prop
  C['x-row-chevron'].attrs = { ...C['x-row-chevron'].attrs, name: ['chevron-right', 'chevron-down', 'chevron-up'] };
  C['x-row-chevron'].props = [];
  C['x-row-chevron'].summary = 'Trailing chevron icon of a row or bar (chevron-right direct navigation / header, chevron-down expandable): 20dp, repeated inline by each caller';
  patch('x-row-chevron', '{{glyph}}', '<x-herdr-icon name="{{name}}"></x-herdr-icon>', ':host { width: var(--size-icon-s); }');
  patch('x-herdr-workspace-header', '<span class="g">›</span>', `<span class="g">${I('chevron-right')}</span>`, '.g { display: flex; }');
  // x-herdr-agent-row: chevron-icon replaces chevron-glyph
  const R = C['x-herdr-agent-row']; const { 'chevron-glyph': _g, ...ra } = R.attrs; R.attrs = { ...ra, 'chevron-icon': ['chevron-right', 'chevron-down', 'chevron-up'] };
  patch('x-herdr-agent-row', '<span class="g">{{chevron-glyph}}</span>', '<span class="g"><x-herdr-icon name="{{chevron-icon}}"></x-herdr-icon></span>', '.g { display: flex; width: var(--size-icon-s); }');
  patch('x-herdr-collapsible-section', '<span class="c"></span>', `<span class="c"><span class="dn">${I('chevron-down')}</span><span class="up">${I('chevron-up')}</span></span>`,
    '.c { display: flex; }\n.up { display: none; } :host([expanded="true"]) .dn { display: none; } :host([expanded="true"]) .up { display: flex; }');
  patch('x-herdr-section-header', '<div class="x">×</div>', `<div class="x">${I('close')}</div>`);
  patch('x-herdr-select-field', '<span class="g">▾</span>', `<span class="g">${I('chevron-down')}</span>`, '.g { display: flex; }');
  patch('x-feed-accordion-header', '<span class="ex">⤢</span><span class="fold">▴</span>', `<span class="ex">${I('open-in-full')}</span><span class="fold">${I('chevron-up')}</span>`, '.fold { display: flex; justify-content: center; width: var(--size-icon-s); }');
  patch('x-feed-agent-switcher', '<span class="a">‹</span>', `<span class="a">${I('chevron-left')}</span>`);
  patch('x-feed-agent-switcher', '<span class="a">›</span>', `<span class="a">${I('chevron-right')}</span>`);
  patch('x-herdr-back-button', '<span class="c"></span>', `<span class="c"><x-herdr-icon name="chevron-left" size="l"></x-herdr-icon></span>`, '.c { width: var(--size-icon-l); height: var(--size-icon-l); margin: 0; border: 0; transform: none; }');
  C['x-herdr-top-bar-icon-cell'] = {
    name: 'HerdrTopBarIconCell', source: D + 'herdr_buttons.dart#HerdrTopBarIconCell',
    summary: 'Top bar trailing icon cell, square at Tier 1 height (40dp, 32dp landscape): one S icon centred, e.g. more-vert opening the PANE ACTIONS sheet.',
    attrs: { density: ['portrait', 'landscape'], icon: ['more-vert', 'chevron-right', 'close', 'open-in-full', 'raw'], tone: ['fg', 'muted', 'accent'], selected: ['auto', 'false', 'true'] }, sample: '',
    html: '<x-herdr-icon name="{{icon}}"></x-herdr-icon>',
    css: RESET + `:host { display: flex; align-items: center; justify-content: center; align-self: stretch; flex: none; width: var(--w-back-button); color: var(--color-fg); }
      :host([density="landscape"]) { width: var(--w-back-button-landscape); }
      :host([tone="muted"]), :host([selected="false"]), :host([icon="raw"]:not([tone="accent"])) { color: var(--color-muted); }
      :host([tone="accent"]), :host([selected="true"]) { color: var(--color-accent); }`,
  };
  // inline button: optional icon after the label, or alone when the label is empty
  const B = C['x-herdr-inline-cli-button'];
  B.attrs = { ...B.attrs, icon: ['none', 'close', 'open-in-full', 'arrow-right', 'arrow-left', 'arrow-up', 'arrow-down', 'chevron-right', 'chevron-down'] };
  patch('x-herdr-inline-cli-button', '<div class="b">{{label}}</div>', `<div class="b"><span class="tx">{{label}}</span>${I('{{icon}}').replace('name=', 'class="is" name=')}</div>`,
    '.b { gap: var(--space-4); } .is { display: none; } .tx:empty { display: none; }\n:host(:not([icon="none"])) .is { display: inline-flex; }');
  // action cue: optional trailing icon (s)
  const Q = C['x-herdr-action-cue']; Q.attrs = { ...Q.attrs, icon: ['none', 'chevron-right', 'arrow-right'] };
  patch('x-herdr-action-cue', '{{label}}', `<span class="t">{{label}}</span>${I('{{icon}}')}`, ':host { display: flex; align-items: center; gap: var(--space-4); } .t { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; } x-herdr-icon { display: none; } :host(:not([icon="none"])) x-herdr-icon { display: inline-flex; }');
  // ---- carets: the arrow inside a text label is a FILLED triangle (Material arrow_right / arrow_drop_down / arrow_drop_up), ink height = S cap height (8px) ----
  SHAPES['caret-right'] = '<path class="f" d="M5.6 5L14.4 10L5.6 15Z"/>';
  SHAPES['caret-down'] = '<path class="f" d="M4.4 5.6L15.6 5.6L10 14.4Z"/>';
  SHAPES['caret-up'] = '<path class="f" d="M4.4 14.4L15.6 14.4L10 5.6Z"/>';
  C['x-herdr-icon'].attrs.name = [...C['x-herdr-icon'].attrs.name, 'caret-right', 'caret-down', 'caret-up'];
  C['x-herdr-icon'].html = Object.entries(SHAPES).map(([n, d]) => `<svg class="${n}" viewBox="0 0 20 20">${d.startsWith('<') ? d : `<path d="${d}"/>`}</svg>`).join('');
  C['x-herdr-icon'].css += `\n      svg .f, svg circle { fill: currentColor; stroke: none; }\n      ${['caret-right', 'caret-down', 'caret-up'].map((n) => `:host([name="${n}"]) .${n}`).join(', ')} { display: block; }`;
  C['x-herdr-icon'].summary += ' caret-* are the filled triangles used only inside a text label.';
  // ---- one key chip + one key row (Flutter HerdrKeyChip / HerdrKeyRow) ----
  const KF = `font: var(--text-button-compact); font-size: var(--font-size-m); font-variant-ligatures: none;`;
  C['x-herdr-key-chip'] = {
    name: 'HerdrKeyChip', source: 'app/lib/src/design_system/herdr_terminal_input.dart#HerdrKeyChip',
    summary: 'One key button of a key row: bordered, caps label at font-size-m (no brackets), or an arrow icon alone; tone primary (ENTER) or danger (^C, N). Quick replies and the KEYS drawer use it.',
    attrs: { selected: ['true'], enabled: ['false'], width: ['clip'], density: ['portrait', 'landscape'], tone: ['neutral', 'primary', 'danger'], icon: ['none', 'arrow-up', 'arrow-down', 'arrow-left', 'arrow-right'] }, props: ['label'], sample: '',
    html: '<span class="t">{{label}}</span><x-herdr-icon name="{{icon}}"></x-herdr-icon>',
    css: RESET + `:host { display: inline-flex; flex: none; align-items: center; justify-content: center; gap: var(--space-4); min-width: var(--w-inline-cli); min-height: var(--h-bar-control-portrait); padding: 0 var(--space-8);
        background: var(--color-surface-elevated); color: var(--color-fg); border: 1px solid var(--color-border-strong); border-radius: var(--radius-control-compact); white-space: nowrap; ${KF} }
      :host([density="landscape"]) { min-height: var(--h-bar-control-landscape); }
      .t:empty { display: none; } x-herdr-icon { display: none; } :host(:not([icon="none"])) x-herdr-icon { display: inline-flex; }
      :host([tone="primary"]) { background: var(--color-accent); color: var(--color-accent-fg); border-color: var(--color-accent); }
      :host([tone="danger"]) { color: var(--color-danger); border-color: var(--color-danger); }
          :host([selected="true"]) { background: var(--color-acc-on-elevated); color: var(--color-accent); border-color: var(--color-accent); }
          :host([enabled="false"]) { background: transparent; color: var(--color-muted); border: 1px dashed var(--color-border-strong); }
          :host([width="clip"]) { min-width: 0; max-width: var(--w-chip-max); }
          :host([width="clip"]) .t { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; }`,
  };
  C['x-herdr-key-row'] = {
    name: 'HerdrKeyRow', source: 'app/lib/src/design_system/herdr_terminal_input.dart#HerdrKeyRow',
    summary: 'Key strip with MORE pinned on overflow, wrapping drawer or scrolling quick replies.',
    attrs: { fit: ['equal', 'wrap'], density: ['portrait', 'landscape'], variant: ['dock', 'drawer', 'replies'] }, sample: '',
    html: '<slot></slot>',
    css: RESET + `:host { display: flex; align-items: center; flex: none; gap: var(--space-4); height: var(--h-keys-drawer-portrait); padding: 0 var(--space-6); overflow-x: auto; scrollbar-width: none;
        background: var(--color-surface-elevated); border-top: 1px solid var(--color-border); }
      :host([density="landscape"]) { height: var(--h-keys-drawer-landscape); }
      :host([variant="drawer"]) { border-top-color: var(--color-accent); }
          :host([variant="replies"]) { background: var(--color-acc-on-elevated); }
          :host([fit="equal"]) { gap: var(--space-2); }
          :host([fit="equal"]) ::slotted(x-herdr-key-chip), :host([fit="wrap"]) ::slotted(x-herdr-key-chip) { flex: 1 1 0; min-width: min-content; padding: 0 var(--space-4); }
          :host([fit="wrap"]) { flex-wrap: wrap; height: auto; min-height: var(--h-keys-drawer-portrait); overflow: visible; gap: var(--space-2); padding: var(--space-4) var(--space-6); }
          :host([fit="wrap"][density="landscape"]) { min-height: var(--h-keys-drawer-landscape); }
          :host([variant="dock"]) ::slotted(x-herdr-key-chip[label="MORE"]) { position: sticky; right: 0; }`,
  };
  // arrows inside a label: carets
  C['x-herdr-action-cue'].attrs.icon = ['none', 'caret-right'];
  C['x-herdr-inline-cli-button'].attrs.icon = ['none', 'caret-right', 'caret-down', 'caret-up', 'close', 'open-in-full'];
  C['x-terminal-composer'].html = C['x-terminal-composer'].html.replace('name="chevron-right" ', 'name="caret-up" ').replace('name="chevron-down" ', 'name="caret-down" ');
  C['x-terminal-tail-chip'].html = C['x-terminal-tail-chip'].html.replace('name="arrow-down"', 'name="caret-down"');
})();
// end NAV-P7 icons

// NAV-P7 selection never moves a label (owner decision 2026-12-08): the selected / unselected states of a tab, segment or switch share
// one geometry (the 2px accent rule is a transparent border on every option), so only background and colour mark the selection.
(() => {
  const C = window.KIT.components;
  C['x-herdr-entity-switch-bar'].css += '\n.seg { border-bottom: var(--border-width-accent) solid transparent; }';
  C['x-herdr-segment'].css += '\n:host { border-bottom: var(--border-width-accent) solid transparent; }';
  C['x-herdr-top-bar-cell-button'].css += '\n:host { border-bottom: var(--border-width-accent) solid transparent; }';
})();
// end NAV-P7 selection geometry

// NAV-P7 two-part labels are context-proof: the chip's label and value (and the pill's text) share ONE line-height, so centred in the
// chip they share one baseline (label 1.8947 vs value 1.6364 put the baselines 0.41px apart, which rounds to a visible 1px at some positions).
(() => {
  const C = window.KIT.components;
  C['x-herdr-chip'].css += '\n.k, .v { line-height: 1.5; }';
  C['x-herdr-status-pill'].css += '\n.t { line-height: 1.5; }';
  // key-value row: the 11px label and the 13px value are centred in their cells, which leaves the baselines 1px apart; nudge the label down
  C['x-herdr-key-value-row'].css += '\n.k { padding-top: calc(var(--space-8) + var(--space-2) / 2); }';
  C['x-herdr-telemetry-bar'].css += '\n.t { align-self: stretch; align-items: center; }';
})();
// end NAV-P7 two-part labels

// NAV-P7 type scale (owner decision 2026-12-08): THREE font sizes. This overrides the values of existing text-* tokens, which
// the kit rule normally forbids; accepted because NAV.html is the only mockup on the kit. Weight, family and letter-spacing carry the
// rest of the hierarchy. Glyph sizes (chevrons, close, expand, swipe arrows, agent glyphs) are icon sizes (size-icon-s / size-icon-l), not type.
(() => {
  const K = window.KIT;
  const sizes = { 'font-size-s': '11px', 'font-size-m': '13px', 'font-size-l': '15px',
    'size-icon-s': '16px', 'size-icon-l': '20px' };
  Object.assign(K.tokens, sizes);
  const SCALE = {
    s: ['chip-label', 'chip-value', 'field-tag', 'pill', 'switch-state', 'telemetry', 'telemetry-compact', 'telemetry-status', 'terminal-chip', 'swipe', 'swipe-strong',
      'ws-context', 'header-section', 'chevron', 'chevron-sm', 'close', 'acc-expand', 'swipe-arrow', 'cue', 'section-title', 'appbar-subtitle', 'kv-label', 'row-meta', 'terminal-meta', 'term-raw', 'subtitle', 'button-compact', 'cell',
      'mono-label', 'peek', 'swap-candidate', 'field-error', 'row-subtitle', 'switch-subtitle', 'caption', 'terminal', 'composer-input'],
    m: ['form-kicker', 'bar-title', 'banner-title', 'header-sheet', 'ws-title', 'kv-value-mono', 'kv-value-ui', 'switch-title', 'field-input', 'button', 'button-disabled',
      'acc-name', 'row-title', 'mono-strong', 'mono-body', 'banner-message', 'body-sm', 'body'],
    l: ['appbar-title', 'mono-title'],
  };
  for (const [size, names] of Object.entries(SCALE)) for (const n of names) {
    const t = K.tokens['text-' + n];
    if (!t) { console.warn('type scale: no token text-' + n); continue; }
    K.tokens['text-' + n] = t.replace(/var\(--font-size-[0-9-]+\)/, `var(--font-size-${size})`);
  }
    K.tokens['size-agent-icon'] = 'var(--size-icon-s)';
})();
// end NAV-P7 type scale

// Design rules decided while drawing the NAV mockup (sdp 0.13.0 `rules`). A `check` gets each element of a
// state as the state writes it (attributes, own text, ancestors); where a rule also binds a component's own
// html/css or a token, the check looks the element's component up in the kit, so the breach is listed on
// the state that uses it. `enforced` is the path of the rule's code twin (NAV-P7); a rule without it is a review rule
// (no check) or TRM's (key chips).
(function () {
  const K = window.KIT;
  const GLYPH = /[‹›▸▾▴◂⤢×→←↵⇄↑↓⋮]/;
  const comp = (el) => K.components[el.localName];
  const strip = (s) => String(s || '').replace(/\/\*[\s\S]*?\*\//g, '');
  const bare = (c) => strip(c.html).replace(/\{\{[\w-]+\}\}/g, '') + ' ' + strip(c.css);
  const FONT = { s: '11px', m: '13px', l: '15px' };
  // Token-level breaches, reported on the first x-device of a state.
  const tokenBreach = () => {
    const t = K.tokens;
    if (Object.entries(FONT).some(([k, v]) => t['font-size-' + k] !== v)) return true;
    if (Object.entries(t).some(([n, v]) => { if (!n.startsWith('text-')) return false; const m = [...String(v).matchAll(/var\(--font-size-([\w-]+)\)/g)]; return m.length !== 1 || !(m[0][1] in FONT); })) return true;
    return t['size-icon-s'] !== '16px' || t['size-icon-l'] !== '20px' || t['size-agent-icon'] !== 'var(--size-icon-s)';
  };
  const fontBreach = (c) => {
    const css = strip(c.css);
    return [...css.matchAll(/var\(--font-size-([\w-]+)\)/g)].some((m) => !(m[1] in FONT))
      || [...css.matchAll(/font-size\s*:\s*([^;}]+)/g)].some((m) => !/^var\(--font-size-[sml]\)(\s*!important)?$/.test(m[1].trim()));
  };
  const iconBreach = (el, c) => [...strip(c.css).matchAll(/var\(--size-icon-([\w-]+)\)/g)].some((m) => (m[1] !== 's' && m[1] !== 'l') || (m[1] === 'l' && !['x-herdr-icon', 'x-herdr-back-button'].includes(el.localName)))
    || (/\ssize=["']l["']/.test(c.html || '') && el.localName !== 'x-herdr-back-button');
  const textOf = (el) => [...el.childNodes].filter((n) => n.nodeType === 3).map((n) => n.data).join('');

  K.rules = [
    { rule: 'Type: text uses three sizes only, font-size-s 11 (meta), font-size-m 13 (body, buttons, row titles) and font-size-l 15 (card and modal titles); weight, family and spacing carry the rest.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => (el.localName === 'x-device' && tokenBreach()) || (comp(el) && fontBreach(comp(el))) },
    { rule: 'An icon is the HerdrIcon component, never a text character (‹ › ▸ ◂ ▾ ▴ ⤢ × → ← ↑ ↓ ↵ ⇄ ⋮), which only terminal output may show.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => {
        if (comp(el) && GLYPH.test(bare(comp(el)))) return true;
        if (el.closest('x-terminal-view')) return false;
        return [...el.attributes].some((a) => GLYPH.test(a.value) && a.name !== 'data-goto' && !(a.name === 'text' && el.localName === 'x-feed-pane-preview-body')) || GLYPH.test(textOf(el));
      } },
    { rule: 'Icons come in two sizes: size-icon-l 20 for the top bar\'s back chevron only, size-icon-s 16 for every other icon.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => (el.localName === 'x-herdr-icon' && el.getAttribute('size') === 'l') || (comp(el) && iconBreach(el, comp(el))) },
    { rule: 'An arrow inside a text label is a filled caret (caret-right / caret-down / caret-up) as tall as the label\'s capitals; a stroked chevron only stands alone.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => (el.hasAttribute('icon') && !!el.getAttribute('label') && !/^(none|caret-(right|down|up))$/.test(el.getAttribute('icon')))
        || (/^x-(herdr-action-cue|herdr-inline-cli-button)$/.test(el.localName) && (comp(el).attrs?.icon || []).some((v) => !/^(none|caret-(right|down|up)|close|open-in-full)$/.test(v))) },
    { rule: 'The top bar: back, only when the screen has a parent, is the first cell and a chevron without label; the title is centered on the bar (the workspace title shifts only as far as uneven cells require); popover triggers carry no caret, and an open one is a tab joined to its sheet; a modal\'s backdrop shows its opener\'s header.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => (el.localName === 'x-herdr-back-button' && (el.hasAttribute('label') || !!el.textContent.trim() || !!el.previousElementSibling))
        || (el.localName === 'x-herdr-popover-button' && (el.hasAttribute('icon') || /caret|[▸▾▴]/.test(el.getAttribute('label') || ''))) },
    { rule: 'One header model across portrait, landscape and tablet: only density changes.' },
    { rule: 'A selected state changes colour and background only, never padding, border width, weight or size.' },
    { rule: 'Banners are never full-bleed: they sit in the screen\'s gutter (12dp, 8dp in the feed) on every side.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => el.localName === 'x-herdr-banner' && (!el.hasAttribute('inset') || el.getAttribute('inset') === 'none') && !el.closest('x-padding, x-herdr-modal-dialog') },
    { rule: 'A feed sheet runs from its open tab to the screen bottom, its actions sit in a pinned footer, and it closes with its header × only.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => (el.localName === 'x-herdr-top-sheet' && el.getAttribute('full-height') !== 'true')
        || (/^x-herdr-(primary|secondary|danger)-button$/.test(el.localName) && /^close$/i.test(el.getAttribute('label') || '') && (!!el.closest('x-herdr-top-sheet') || (!!el.closest('x-herdr-footer-bar') && !!el.closest('x-herdr-scaffold')?.querySelector('x-herdr-top-sheet')))) },
    { rule: 'A modal carries no status badge: its top rule and title carry the status.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => el.localName === 'x-herdr-modal-dialog' && (el.hasAttribute('badge-label') || (el.hasAttribute('badge-tone') && el.getAttribute('badge-tone') !== 'none')) },
    { rule: 'A read-only field shows only the read-only variant, never a trailing tag such as FIXED; a value the user can never change is not a field.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => ((el.getAttribute('read-only') === 'true' || el.localName === 'x-herdr-read-only-badge') && el.hasAttribute('trailing-tag')) || /^(fixed|read[- ]?only)$/i.test((el.getAttribute('trailing-tag') || el.getAttribute('badge-text') || '').trim()) },
    { rule: 'Every icon-only button is the borderless icon cell, one style everywhere.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => el.localName === 'x-herdr-icon-button' || (el.localName === 'x-herdr-inline-cli-button' && el.hasAttribute('icon') && el.getAttribute('icon') !== 'none' && !el.getAttribute('label')) },
    { rule: 'Key chips are bordered buttons. Fixed legends use caps at font-size-m without brackets, with arrows shown as icons.',
      enforced: 'app/test/design_system/terminal_key_legends_test.dart',
      check: (el) => el.localName === 'x-herdr-key-chip' && !el.closest('x-herdr-key-row[variant="replies"]') && /[\[\]]/.test(el.getAttribute('label') || '') },
    { rule: 'Screen-wide actions sit in the screen\'s footer, never in a bar of their own mid-screen.' },
    { rule: 'In any screen of any spec, the primary action of a row of buttons (a pinned footer, a modal\'s actions, a sheet footer, buttons side by side) is its trailing button: the secondary actions keep their order before it, a danger action that is not the primary comes first, and a destructive confirm that is the primary trails after its Cancel.',
      enforced: 'app/test/design_system/kit_rules_test.dart',
      check: (el) => el.localName === 'x-herdr-primary-button' && !!el.closest('x-herdr-footer-bar, x-herdr-dialog-actions')
        && !!el.nextElementSibling && /^x-herdr-(primary|secondary|danger|danger-outline|disabled)-button$/.test(el.nextElementSibling.localName) },
  ];
})();
// end NAV-P7 rules

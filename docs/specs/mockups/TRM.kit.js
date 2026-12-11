// TRM additions to the shared mockup kit (TRM.md: terminal rendering, input dock, voice). TRM-P2 / TRM-P3 / TRM-P4 move these into kit.js.
// Everything here is either a new token, a new variant of a kit entry (attrs + the css that draws it), or a new component.
(() => {
  const F = (n) => `font: var(--text-${n}); font-variant-ligatures: none;`;
  const ELL = 'overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0;';
  const RESET = ':host, *, *::before, *::after { box-sizing: border-box; }\n';

  // ---- always-dark terminal palette (TRM.md 3.1): the body is dark in both app themes, so these are shared tokens ----
  const PAL = ['#475569', '#f87171', '#4ade80', '#fbbf24', '#60a5fa', '#c084fc', '#2dd4bf', '#cbd5e1',
    '#94a3b8', '#fca5a5', '#86efac', '#fde047', '#93c5fd', '#d8b4fe', '#5eead4', '#f8fafc'];
  const palTokens = Object.fromEntries(PAL.map((c, i) => [`color-ansi-pal-${i}`, c]));
  // The palette overrides the view applies to the ANSI lines only: the chrome (meta line, tail chip) keeps the app theme.
  const darkBody = [
    '--color-fg: var(--color-ansi-fg)', '--color-bg: var(--color-ansi-bg)', '--color-muted: var(--color-ansi-muted)',
    '--color-accent: var(--color-ansi-link)', '--color-sel-bg: var(--color-ansi-sel)',
    ...PAL.map((_, i) => `--color-ansi-${i}: var(--color-ansi-pal-${i})`),
  ].join(';\n          ');

  // ---- icons drawn from the 20x20 stroked shapes of x-herdr-icon: a data-uri mask kept in one token each ----
  const svg = (d) => `url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 20 20' fill='none' stroke='%23000' stroke-width='2.2' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='${d}'/%3E%3C/svg%3E")`;
  const MIC = 'M10 2.5A2.5 2.5 0 0 1 12.5 5V10A2.5 2.5 0 0 1 7.5 10V5A2.5 2.5 0 0 1 10 2.5Z M5 9.5A5 5 0 0 0 15 9.5 M10 14.5V17.5';
  const iconTokens = {
    'icon-raw': svg('M3.5 4.5H16.5V15.5H3.5Z M6.5 8L9.5 10.5L6.5 13 M11 13H13.5'),
    'icon-mic': svg(MIC),
    'icon-mic-off': svg(MIC + ' M3.5 3.5L16.5 16.5'),
  };
  const mask = (tok) => `-webkit-mask: var(--icon-${tok}) center / contain no-repeat; mask: var(--icon-${tok}) center / contain no-repeat;`;
  const IND = ['1', '2', '3', '4', '5', '6', '7', '8'];

  (window.KIT_ADD = window.KIT_ADD || []).push({
    spec: 'TRM',
    tokens: {
      'color-ansi-bg': '#090D12', 'color-ansi-fg': '#E6EDF3', 'color-ansi-muted': '#9FB0C3', 'color-ansi-link': '#14B8A6', 'color-ansi-sel': '#14B8A620',
      ...palTokens, ...iconTokens,
      'w-term-cell': '1ch', 'h-composer-lines-2': '29px', 'h-composer-lines-4': '58px',
    },
    themes: {},
    components: {
      // ---- icons: RAW toggle (Material Icons.terminal) and the mic (Icons.mic, Icons.mic_off) ----
      'x-herdr-icon': {
        attrs: { name: ['raw', 'mic', 'mic-off'] },
        css: `:host([name="raw"])::before, :host([name="mic"])::before, :host([name="mic-off"])::before { content: ""; display: block; width: 100%; height: 100%; background: currentColor; }
          :host([name="raw"])::before { ${mask('raw')} }
          :host([name="mic"])::before { ${mask('mic')} }
          :host([name="mic-off"])::before { ${mask('mic-off')} }`,
      },
      // ---- RAW toggle cell (TRM.md 5): muted in Readable, accent in RAW ----
      'x-herdr-top-bar-icon-cell': {
        attrs: { icon: ['raw'], tone: ['muted', 'accent'] },
        css: `:host([tone="muted"]) { color: var(--color-muted); }
          :host([tone="accent"]) { color: var(--color-accent); }`,
      },
      // ---- key chips (TRM.md 6.2 / 6.3) ----
      'x-herdr-key-chip': {
        attrs: { selected: ['true'], enabled: ['false'], width: ['clip'] },
        css: `:host([selected="true"]) { background: var(--color-acc-on-elevated); color: var(--color-accent); border-color: var(--color-accent); }
          :host([enabled="false"]) { background: transparent; color: var(--color-muted); border: 1px dashed var(--color-border-strong); }
          :host([width="clip"]) { min-width: 0; max-width: var(--w-chip-max); }
          :host([width="clip"]) .t { ${ELL} }`,
      },
      'x-herdr-key-row': {
        attrs: { variant: ['replies'], fit: ['equal', 'wrap'] },
        css: `:host([variant="replies"]) { background: var(--color-acc-on-elevated); }
          :host([fit="equal"]) { gap: var(--space-2); }
          :host([fit="equal"]) ::slotted(x-herdr-key-chip), :host([fit="wrap"]) ::slotted(x-herdr-key-chip) { flex: 1 1 0; min-width: min-content; padding: 0 var(--space-4); }
          :host([fit="wrap"]) { flex-wrap: wrap; height: auto; min-height: var(--h-keys-drawer-portrait); overflow: visible; gap: var(--space-2); padding: var(--space-4) var(--space-6); }
          :host([fit="wrap"][density="landscape"]) { min-height: var(--h-keys-drawer-landscape); }`,
      },
      // ---- the terminal body (TRM.md 3): always dark, one text size and line height, bottom-anchored ----
      'x-terminal-view': {
        attrs: { body: ['ansi'], anchor: ['bottom'] },
        css: `:host([body="ansi"]) { background: var(--color-ansi-bg); }
          :host([body="ansi"]) .c { ${F('term-raw')} color: var(--color-ansi-fg);
          ${darkBody}; }
          ::slotted(x-ansi-line[wrap="cut"]) { white-space: pre; overflow: hidden; }
          :host([anchor="bottom"]) .s { justify-content: flex-end; }`,
      },
      'x-ansi-line': {
        attrs: { indent: IND, wrap: ['cut'] },
        css: IND.map((n) => `:host([indent="${n}"]) { padding-left: calc(var(--w-term-cell) * ${n}); text-indent: calc(var(--w-term-cell) * -${n}); }`).join('\n'),
      },
      'x-ansi-span': {
        attrs: { bg: ['red', 'green', 'blue', 'cyan'] },
        css: [['red', 1], ['green', 2], ['blue', 4], ['cyan', 6]].map(([n, i]) => `:host([bg="${n}"]) { background: var(--color-ansi-${i}); }`).join('\n'),
      },
      // ---- the composer (TRM.md 6.4 / 7): the mic takes the place of the KEYS toggle, no enter-mode box, a field that grows ----
      'x-terminal-composer': {
        attrs: { mic: ['idle', 'held', 'finalizing', 'denied', 'none'], field: ['multi', 'scroll', 'scroll-2', 'readonly'] },
        css: `:host([mic]) .k span, :host([mic]) .m { display: none; }
          :host([mic]) .k { width: var(--h-composer-control-portrait); padding: 0; }
          :host([mic][density="landscape"]) .k { width: var(--h-composer-control-landscape); }
          :host([mic]) .k::before { content: ""; display: block; width: var(--size-icon-s); height: var(--size-icon-s); background: currentColor; ${mask('mic')} }
          :host([mic="held"]) .k { background: var(--color-accent); color: var(--color-accent-fg); }
          :host([mic="finalizing"]) .k { background: var(--color-neutral-bg); color: var(--color-muted); }
          :host([mic="denied"]) .k { color: var(--color-muted); border: 1px dashed var(--color-border-strong); }
          :host([mic="denied"]) .k::before { ${mask('mic-off')} }
          :host([mic="none"]) .k { display: none; }
          :host([mic="held"]) .dr:not(:empty) + .ph, :host([mic="finalizing"]) .dr:not(:empty) + .ph { display: inline; margin-left: var(--space-4); }
          :host([field]) { align-items: flex-end; }
          :host([field]) .box { align-items: flex-start; padding-top: var(--space-8); padding-bottom: var(--space-8); }
          :host([field]) .in { white-space: normal; overflow-wrap: anywhere; text-overflow: clip; }
          :host([field="scroll"]) .in, :host([field="scroll-2"]) .in { display: flex; flex-direction: column; justify-content: flex-end; overflow: hidden; }
          :host([field="scroll"]) .in { height: var(--h-composer-lines-4); }
          :host([field="scroll-2"]) .in { height: var(--h-composer-lines-2); }
          :host([field="readonly"]) .box { background: var(--color-surface-elevated); border: 1px dashed var(--color-border-strong); }
          :host([field="readonly"]) .in { color: var(--color-muted); }`,
      },
      // ---- NAV's meta line, kept as chrome above the terminal body (TRM.md 1) ----
      'x-terminal-meta-line': {
        name: 'TerminalMetaLine',
        summary: 'The meta line of the pane body (cwd, chips, rev) ending with the sync state · LIVE / · SYNCING… / · STALE / · STREAM DEGRADED: NAV chrome above the dark terminal body, in the app theme',
        attrs: { host: ['live', 'syncing', 'stale', 'degraded', 'none'] }, props: ['meta'], sample: '',
        html: '<span class="t">{{meta}}</span><span class="s"></span>',
        css: RESET + `:host { display: flex; flex: none; gap: var(--space-6); padding: var(--space-6) var(--space-10); background: var(--color-bg); border-bottom: 1px solid var(--color-border); ${F('terminal-meta')} color: var(--color-muted); }
          .t { flex: 0 1 auto; ${ELL} }
          .s { flex: none; color: var(--color-ok); }
          .s::before { content: "· LIVE"; }
          :host([host="syncing"]) .s, :host([host="stale"]) .s, :host([host="degraded"]) .s { color: var(--color-warn); }
          :host([host="none"]) .s { display: none; }
          :host([host="syncing"]) .s::before { content: "· SYNCING…"; }
          :host([host="stale"]) .s::before { content: "· STALE"; }
          :host([host="degraded"]) .s::before { content: "· STREAM DEGRADED"; }`,
      },
    },
  });
})();

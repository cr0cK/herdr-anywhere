// TRM voice additions to the shared mockup kit. TRM-P4 moves these into kit.js.
// Everything here is either a new token, a new variant of a kit entry (attrs + the css that draws it), or a new component.
(() => {
  // ---- icons drawn from the 20x20 stroked shapes of x-herdr-icon: a data-uri mask kept in one token each ----
  const svg = (d) => `url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 20 20' fill='none' stroke='%23000' stroke-width='2.2' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='${d}'/%3E%3C/svg%3E")`;
  const MIC = 'M10 2.5A2.5 2.5 0 0 1 12.5 5V10A2.5 2.5 0 0 1 7.5 10V5A2.5 2.5 0 0 1 10 2.5Z M5 9.5A5 5 0 0 0 15 9.5 M10 14.5V17.5';
  const iconTokens = {
    'icon-mic': svg(MIC),
    'icon-mic-off': svg(MIC + ' M3.5 3.5L16.5 16.5'),
  };
  const mask = (tok) => `-webkit-mask: var(--icon-${tok}) center / contain no-repeat; mask: var(--icon-${tok}) center / contain no-repeat;`;

  (window.KIT_ADD = window.KIT_ADD || []).push({
    spec: 'TRM',
    tokens: iconTokens,
    themes: {},
    components: {
      // ---- mic icons (Icons.mic, Icons.mic_off) ----
      'x-herdr-icon': {
        attrs: { name: ['mic', 'mic-off'] },
        css: `:host([name="mic"])::before, :host([name="mic-off"])::before { content: ""; display: block; width: 100%; height: 100%; background: currentColor; }
          :host([name="mic"])::before { ${mask('mic')} }
          :host([name="mic-off"])::before { ${mask('mic-off')} }`,
      },
      // ---- composer mic ----
      'x-terminal-composer': {
        attrs: { mic: ['idle', 'held', 'finalizing', 'denied', 'none'] },
        css: `:host([mic]) .k span, :host([mic]) .m { display: none; }
          :host([mic]) .k { display: flex; width: var(--h-composer-control-portrait); padding: 0; }
          :host([mic][density="landscape"]) .k { width: var(--h-composer-control-landscape); }
          :host([mic]) .k::before { content: ""; display: block; width: var(--size-icon-s); height: var(--size-icon-s); background: currentColor; ${mask('mic')} }
          :host([mic="held"]) .k { background: var(--color-accent); color: var(--color-accent-fg); }
          :host([mic="finalizing"]) .k { background: var(--color-neutral-bg); color: var(--color-muted); }
          :host([mic="denied"]) .k { color: var(--color-muted); border: 1px dashed var(--color-border-strong); }
          :host([mic="denied"]) .k::before { ${mask('mic-off')} }
          :host([mic="none"]) .k { display: none; }
          :host([mic="held"]) .dr:not(:empty) + .ph, :host([mic="finalizing"]) .dr:not(:empty) + .ph { display: inline; margin-left: var(--space-4); }`,
      },
    },
  });
})();

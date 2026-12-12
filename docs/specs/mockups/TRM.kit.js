// TRM additions to the shared mockup kit (TRM.md: terminal rendering, input dock, voice). TRM-P2 / TRM-P3 / TRM-P4 move these into kit.js.
// Everything here is either a new token, a new variant of a kit entry (attrs + the css that draws it), or a new component.
(() => {
  const ELL = 'overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0;';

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
    tokens: {
      ...iconTokens,
      'h-composer-lines-2': '29px', 'h-composer-lines-4': '58px',
    },
    themes: {},
    components: {
      // ---- mic icons (Icons.mic, Icons.mic_off) ----
      'x-herdr-icon': {
        attrs: { name: ['mic', 'mic-off'] },
        css: `:host([name="mic"])::before, :host([name="mic-off"])::before { content: ""; display: block; width: 100%; height: 100%; background: currentColor; }
          :host([name="mic"])::before { ${mask('mic')} }
          :host([name="mic-off"])::before { ${mask('mic-off')} }`,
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
    },
  });
})();

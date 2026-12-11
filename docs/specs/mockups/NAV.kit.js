// NAV additions to the shared mockup kit. NAV-P9 moves these into kit.js.
(window.KIT_ADD = window.KIT_ADD || []).push({
  spec: 'NAV',
  components: {
    // The existing title slot uses flexible space between the intrinsic side cells.
    'x-herdr-top-bar': {
      attrs: { 'title-layout': ['workspace'] },
      css: `:host([title-layout="workspace"]) {
          display: grid;
          grid-template-columns: minmax(max-content, 1fr) minmax(0, max-content) minmax(max-content, 1fr);
        }
        :host([title-layout="workspace"]) .m {
          justify-content: center;
          overflow: hidden;
          padding-inline: var(--space-8);
        }
        :host([title-layout="workspace"]) .t { justify-content: flex-end; }`,
    },
    'x-herdr-workspace-title': {
      name: 'HerdrWorkspaceTitle',
      summary: 'Centered workspace feed title with the host subtitle above the workspace name.',
      attrs: { density: ['portrait', 'landscape'] },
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
    },
  },
});

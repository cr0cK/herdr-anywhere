// NAV additions to the shared mockup kit. NAV-P9 builds this component in Flutter and moves it into kit.js.
(window.KIT_ADD = window.KIT_ADD || []).push({
  spec: 'NAV',
  components: {
    'x-herdr-workspace-title': {
      name: 'HerdrWorkspaceTitle',
      summary: 'Centered workspace feed title with the host subtitle above the workspace name.',
      attrs: { density: ['portrait', 'landscape'] },
      props: ['host', 'workspace'],
      sample: '',
      html: '<div class="host">{{host}}</div><div class="workspace">{{workspace}}</div>',
      css: `:host {
          display: flex;
          flex-direction: column;
          justify-content: center;
          text-align: center;
          color: var(--color-fg);
          pointer-events: none;
        }
        :host-context(x-herdr-top-bar) {
          position: absolute;
          inset: 0 calc(var(--w-back-button) + var(--space-8)) 1px;
        }
        :host-context(x-herdr-top-bar):host([density="landscape"]) {
          inset-inline: calc(var(--w-back-button-landscape) + var(--space-8));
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

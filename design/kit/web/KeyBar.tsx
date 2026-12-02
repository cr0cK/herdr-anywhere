import type { KitProps } from './types';

type Tone = 'neutral' | 'positive' | 'destructive';

type Key = { key: string; label: string; tone: Tone };

const ICONS: Record<Tone, string | null> = {
  neutral: null,
  positive: 'check',
  destructive: 'stop',
};

// Entry syntax: `key` or `key:Label` or `key:Label:tone`, entries joined by commas.
// An unknown tone falls back to neutral; an entry without a key is dropped.
function parseKeys(raw: string): Key[] {
  const out: Key[] = [];
  for (const entry of raw.split(',')) {
    const [key = '', label = '', tone = ''] = entry.split(':').map((part) => part.trim());
    if (key.length === 0) continue;
    const safeTone: Tone = tone === 'positive' || tone === 'destructive' ? tone : 'neutral';
    out.push({ key, label, tone: safeTone });
  }
  return out;
}

export default function KeyBar({ variant, state, props }: KitProps) {
  const expanded = variant.mode === 'expanded';
  const disabled = state === 'disabled';
  const keys = parseKeys(String(props.keys ?? ''));
  return (
    <div className="key-bar" data-mode={expanded ? 'expanded' : 'collapsed'} data-state={state}>
      <button
        type="button"
        className="key-bar__toggle"
        aria-expanded={expanded}
        disabled={disabled}
      >
        {String(props.label)} {expanded ? '▾' : '▸'}
      </button>
      {expanded ? (
        <div className="key-bar__keys" role="group" aria-label={String(props.label)}>
          {keys.map((item, index) => {
            const icon = ICONS[item.tone];
            return (
              <button
                key={`${item.key}-${index}`}
                type="button"
                className={`key-bar__key key-bar__key--${item.tone}`}
                disabled={disabled}
              >
                {icon ? <span className="key-bar__icon" data-icon={icon} aria-hidden="true" /> : null}
                <code className="key-bar__code">{item.key}</code>
                {item.label ? <span className="key-bar__label">{item.label}</span> : null}
              </button>
            );
          })}
        </div>
      ) : null}
    </div>
  );
}

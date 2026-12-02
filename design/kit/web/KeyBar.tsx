import type { KitProps } from './types';

export default function KeyBar({ variant, state, props }: KitProps) {
  const expanded = variant.mode === 'expanded';
  const disabled = state === 'disabled';
  const keys = String(props.keys ?? '')
    .split(',')
    .map((key) => key.trim())
    .filter((key) => key.length > 0);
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
          {keys.map((key) => (
            <button key={key} type="button" className="key-bar__key" disabled={disabled}>
              {key}
            </button>
          ))}
        </div>
      ) : null}
    </div>
  );
}

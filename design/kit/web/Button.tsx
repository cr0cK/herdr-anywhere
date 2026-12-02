import type { KitProps } from './types';

export default function Button({ variant, state, props }: KitProps) {
  const kind = variant.kind ?? 'primary';
  const emphasis = variant.emphasis ?? 'filled';
  const width = variant.width ?? 'inline';
  const loading = state === 'loading';
  return (
    <button
      type="button"
      className={`button button--${kind} button--${emphasis} button--${width}`}
      data-state={state}
      disabled={state === 'disabled'}
      aria-disabled={loading ? true : undefined}
      aria-busy={loading ? true : undefined}
    >
      {props.icon ? (
        <span className="button__icon" data-icon={String(props.icon)} aria-hidden="true" />
      ) : null}
      {String(props.label)}
      {loading ? <span aria-hidden="true">...</span> : null}
    </button>
  );
}

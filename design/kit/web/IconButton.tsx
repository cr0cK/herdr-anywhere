import type { KitProps } from './types';

export default function IconButton({ variant, state, props }: KitProps) {
  const visible = variant.label === 'visible';
  return (
    <button
      type="button"
      className="icon-button"
      aria-label={String(props.label)}
      aria-pressed={state === 'pressed'}
      data-state={state}
      data-label={visible ? 'visible' : 'hidden'}
      disabled={state === 'disabled'}
    >
      <span className="icon-button__icon" data-icon={String(props.icon)} aria-hidden="true" />
      {visible ? (
        <span className="icon-button__label" aria-hidden="true">
          {String(props.label)}
        </span>
      ) : null}
    </button>
  );
}

import type { KitProps } from './types';

export default function IconButton({ variant, state, props }: KitProps) {
  const label = String(props.label);
  const name = props.badge ? `${label}, ${String(props.badge)}` : label;
  return (
    <button
      type="button"
      className={`icon-button icon-button--${variant.kind ?? 'ghost'}`}
      aria-label={name}
      title={name}
      aria-pressed={state === 'selected' ? true : undefined}
      data-state={state}
      disabled={state === 'disabled'}
    >
      <span className="icon-button__icon" data-icon={String(props.icon)} aria-hidden="true" />
      {props.badge ? (
        <span className="icon-button__badge" aria-hidden="true">
          {String(props.badge)}
        </span>
      ) : null}
    </button>
  );
}

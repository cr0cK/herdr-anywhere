import type { KitProps } from './types';

export default function IconButton({ variant, state, props }: KitProps) {
  return (
    <button
      type="button"
      className={`icon-button icon-button--${variant.kind ?? 'ghost'}`}
      aria-label={String(props.label)}
      title={String(props.label)}
      aria-pressed={state === 'selected' ? true : undefined}
      data-state={state}
      disabled={state === 'disabled'}
    >
      <span className="icon-button__icon" data-icon={String(props.icon)} aria-hidden="true" />
    </button>
  );
}

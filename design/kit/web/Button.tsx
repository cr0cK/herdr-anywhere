import type { KitProps } from './types';

export default function Button({ variant, state, props }: KitProps) {
  const width = variant.width === 'fill' ? ' button--fill' : '';
  return (
    <button
      type="button"
      className={`button button--${variant.kind ?? 'primary'}${width}`}
      data-state={state}
      disabled={state === 'disabled'}
    >
      {props.icon ? (
        <span className="button__icon" data-icon={String(props.icon)} aria-hidden="true" />
      ) : null}
      {String(props.label)}
    </button>
  );
}

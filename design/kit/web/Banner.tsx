import type { KitProps } from './types';

export default function Banner({ variant, props, slots }: KitProps) {
  const kind = variant.kind ?? 'info';
  return (
    <div className={`banner banner--${kind}`} role={kind === 'danger' ? 'alert' : 'status'}>
      <span className="banner__icon" data-icon={String(props.icon)} aria-hidden="true" />
      <span className="banner__label">{String(props.label)}</span>
      {slots.actions ? <div className="banner__actions">{slots.actions}</div> : null}
      {props.onDismiss ? (
        <button type="button" className="banner__dismiss">
          Dismiss
        </button>
      ) : null}
    </div>
  );
}

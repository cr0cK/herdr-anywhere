import type { KitProps } from './types';

export default function Banner({ variant, props, slots }: KitProps) {
  return (
    <div className={`banner banner--${variant.kind ?? 'neutral'}`} role="status">
      <span className="banner__icon" data-icon={String(props.icon)} aria-hidden="true" />
      <span className="banner__text">
        {props.title ? <strong className="banner__title">{String(props.title)}</strong> : null}
        <span className="banner__label">{String(props.label)}</span>
      </span>
      {slots.actions ? <span className="banner__actions">{slots.actions}</span> : null}
      {slots.dismiss ? <span className="banner__dismiss">{slots.dismiss}</span> : null}
    </div>
  );
}

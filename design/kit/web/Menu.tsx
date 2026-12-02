import type { KitProps } from './types';

export default function Menu({ props, slots }: KitProps) {
  const heading = props.heading ? String(props.heading) : null;
  return (
    <div className="menu" role="menu" aria-label={heading ?? undefined}>
      {heading ? <div className="menu__heading">{heading}</div> : null}
      <div className="menu__items">{slots.items}</div>
      {slots.footer ? <div className="menu__footer">{slots.footer}</div> : null}
    </div>
  );
}

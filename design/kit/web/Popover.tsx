import type { KitProps } from './types';

export default function Popover({ props, slots }: KitProps) {
  return (
    <section className="popover" role="dialog" aria-label={String(props.title)}>
      <h2 className="popover__title">{String(props.title)}</h2>
      <div className="popover__rows">{slots.rows}</div>
      {slots.footer ? <div className="popover__footer">{slots.footer}</div> : null}
    </section>
  );
}

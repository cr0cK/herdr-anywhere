import type { KitProps } from './types';

export default function Menu({ props, slots }: KitProps) {
  return (
    <div className="menu" role="group" aria-label={String(props.label)}>
      {slots.items}
    </div>
  );
}

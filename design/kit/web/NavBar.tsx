import type { KitProps } from './types';

export default function NavBar({ variant, props, slots }: KitProps) {
  return (
    <nav
      className="nav-bar"
      data-placement={variant?.placement ?? 'bar'}
      aria-label={String(props.label)}
    >
      {slots.items}
    </nav>
  );
}

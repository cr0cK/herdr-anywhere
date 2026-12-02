import type { KitProps } from './types';

const DESTINATIONS = [
  { id: 'feed', label: 'Feed', icon: 'home' },
  { id: 'hosts', label: 'Hosts', icon: 'server' },
  { id: 'keys', label: 'Keys', icon: 'key' },
];

export default function NavBar({ variant, props }: KitProps) {
  const placement = variant.placement ?? 'bottom';
  return (
    <nav className={`nav-bar nav-bar--${placement}`} aria-label={String(props.label)}>
      {DESTINATIONS.map((d) => {
        const selected = props.selected === d.id;
        return (
          <a
            key={d.id}
            href={`#${d.id}`}
            className="nav-bar__item"
            aria-current={selected ? 'page' : undefined}
            data-selected={selected ? 'true' : undefined}
          >
            <span className="nav-bar__icon" data-icon={d.icon} aria-hidden="true" />
            <span className="nav-bar__label">{d.label}</span>
          </a>
        );
      })}
    </nav>
  );
}

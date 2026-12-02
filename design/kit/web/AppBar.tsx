import type { KitProps } from './types';

export default function AppBar({ props, slots }: KitProps) {
  const hasTitleSlot = slots.title !== undefined && slots.title !== null;
  return (
    <header className="app-bar">
      {slots.leading}
      {hasTitleSlot ? (
        <div className="app-bar__title app-bar__title--slot">{slots.title}</div>
      ) : (
        <div className="app-bar__title">
          <span className="app-bar__text">{String(props.title ?? '')}</span>
          {props.subtitle ? <span className="app-bar__subtitle">{String(props.subtitle)}</span> : null}
        </div>
      )}
      {slots.actions}
    </header>
  );
}

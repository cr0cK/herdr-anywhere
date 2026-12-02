import type { KitProps } from './types';

export default function AppBar({ variant, props, slots }: KitProps) {
  const kind = variant.kind ?? 'page';
  const title = props.title ? String(props.title) : '';
  const badge = props.badge ? String(props.badge) : '';
  return (
    <header className={`app-bar app-bar--${kind}`}>
      {slots.back ? <div className="app-bar__back">{slots.back}</div> : null}
      {kind === 'page' ? slots.leading : null}
      {title ? <span className="app-bar__title">{title}</span> : null}
      {slots.context ? <div className="app-bar__context">{slots.context}</div> : null}
      {kind === 'minimal' ? null : <div className="app-bar__actions">{slots.actions}</div>}
      {badge || slots.badge ? (
        <div className="app-bar__badge">
          {badge ? <span className="app-bar__badge-text">{badge}</span> : null}
          {slots.badge}
        </div>
      ) : null}
      {kind === 'feed' ? <div className="app-bar__triage">{slots.triage}</div> : null}
    </header>
  );
}

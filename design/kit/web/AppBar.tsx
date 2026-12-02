import type { KitProps } from './types';

export default function AppBar({ variant, props, slots }: KitProps) {
  const kind = variant.kind ?? 'page';
  const title = props.title ? String(props.title) : '';
  return (
    <header className={`app-bar app-bar--${kind}`}>
      {kind === 'page' ? slots.leading : null}
      {title ? <span className="app-bar__title">{title}</span> : null}
      {kind === 'minimal' ? null : <div className="app-bar__actions">{slots.actions}</div>}
      {kind === 'feed' ? <div className="app-bar__triage">{slots.triage}</div> : null}
    </header>
  );
}

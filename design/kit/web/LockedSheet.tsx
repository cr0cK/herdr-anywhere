import type { KitProps } from './types';

export default function LockedSheet({ variant, props, slots }: KitProps) {
  const side = variant.placement === 'side';
  return (
    <section
      className={side ? 'locked-sheet locked-sheet--side' : 'locked-sheet'}
      role="dialog"
      aria-modal="true"
      aria-label={String(props.title)}
    >
      <header className="locked-sheet__header">
        <h2 className="locked-sheet__title">{String(props.title)}</h2>
      </header>
      <div
        className="locked-sheet__body"
        role="region"
        tabIndex={0}
        aria-label={String(props.title)}
      >{slots.body}</div>
      <div className="locked-sheet__actions">{slots.actions}</div>
    </section>
  );
}

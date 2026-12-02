import type { KitProps } from './types';

export default function Sheet({ variant, props, slots }: KitProps) {
  const side = variant.placement === 'side';
  return (
    <section
      className={side ? 'sheet sheet--side' : 'sheet'}
      role="dialog"
      aria-modal="true"
      aria-label={String(props.title)}
    >
      <header className="sheet__header">
        <h2 className="sheet__title">{String(props.title)}</h2>
      </header>
      <div
        className="sheet__body"
        role="region"
        tabIndex={0}
        aria-label={String(props.title)}
      >{slots.body}</div>
      <div className="sheet__actions">{slots.actions}</div>
    </section>
  );
}

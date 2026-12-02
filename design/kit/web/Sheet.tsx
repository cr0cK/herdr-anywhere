import type { KitProps } from './types';

export default function Sheet({ variant, props, slots }: KitProps) {
  const dismissal = variant.dismissal ?? 'dismissible';
  return (
    <section
      className={`sheet sheet--${dismissal}`}
      role="dialog"
      aria-modal="true"
      aria-label={String(props.title)}
    >
      <h2 className="sheet__title">{String(props.title)}</h2>
      <div className="sheet__body">{slots.body}</div>
      <div className="sheet__actions">{slots.actions}</div>
    </section>
  );
}

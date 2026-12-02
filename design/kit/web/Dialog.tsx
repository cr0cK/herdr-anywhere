import type { KitProps } from './types';

export default function Dialog({ variant, props, slots }: KitProps) {
  const kind = variant.kind ?? 'confirm';
  return (
    <section
      className={`dialog dialog--${kind}`}
      role={kind === 'destructive' ? 'alertdialog' : 'dialog'}
      aria-modal="true"
      aria-label={String(props.title)}
    >
      <h2 className="dialog__title">{String(props.title)}</h2>
      <div className="dialog__body">{slots.body}</div>
      <div className="dialog__actions">{slots.actions}</div>
    </section>
  );
}

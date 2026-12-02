import type { KitProps } from './types';

export default function Dialog({ variant, props, slots }: KitProps) {
  const kind = variant.kind ?? 'default';
  return (
    <section
      className={`dialog dialog--${kind}`}
      role={kind === 'destructive' ? 'alertdialog' : 'dialog'}
      aria-modal="true"
      aria-label={String(props.title)}
    >
      <h2 className="dialog__title">{String(props.title)}</h2>
      <div className="dialog__body">{slots.body}</div>
      {slots.input ? <div className="dialog__input">{slots.input}</div> : null}
      {slots.error ? (
        <div className="dialog__error" role="alert">
          {slots.error}
        </div>
      ) : null}
      <div className="dialog__actions">{slots.actions}</div>
    </section>
  );
}

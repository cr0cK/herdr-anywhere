import type { KitProps } from './types';

export default function LockedDialog({ variant, props, slots }: KitProps) {
  const kind = variant.kind ?? 'default';
  return (
    <section
      className={`locked-dialog locked-dialog--${kind}`}
      role={kind === 'destructive' ? 'alertdialog' : 'dialog'}
      aria-modal="true"
      aria-label={String(props.title)}
    >
      <h2 className="locked-dialog__title">{String(props.title)}</h2>
      <div className="locked-dialog__body">{slots.body}</div>
      {slots.input ? <div className="locked-dialog__input">{slots.input}</div> : null}
      {slots.error ? (
        <div className="locked-dialog__error" role="alert">
          {slots.error}
        </div>
      ) : null}
      <div className="locked-dialog__actions">{slots.actions}</div>
    </section>
  );
}

import type { KitProps } from './types';

export default function Card({ variant, state, props, slots }: KitProps) {
  const kind = variant.kind ?? 'flat';
  const expandable = kind === 'expandable';
  const expanded = expandable && state === 'expanded';
  const title = props.title ? String(props.title) : null;
  const showBody = !expandable || expanded;
  const hasHeader = Boolean(title) || Boolean(slots.header) || expandable;

  return (
    <section className={`card card--${kind}`} data-state={state} aria-label={title ?? undefined}>
      {hasHeader ? (
        <div className="card__header">
          {expandable ? (
            <button
              type="button"
              className="card__toggle"
              aria-expanded={expanded}
              disabled={state === 'disabled'}
            >
              {title ? <span className="card__title">{title}</span> : null}
              <span
                className="card__chevron"
                data-icon={expanded ? 'chevron-up' : 'chevron-down'}
                aria-hidden="true"
              />
            </button>
          ) : title ? (
            <p className="card__title">{title}</p>
          ) : null}
          {slots.header}
        </div>
      ) : null}
      {showBody ? (
        <>
          <div className="card__body">{slots.content}</div>
          {slots.terminal ? <div className="card__terminal">{slots.terminal}</div> : null}
          {slots.footer ? <div className="card__footer">{slots.footer}</div> : null}
        </>
      ) : null}
    </section>
  );
}

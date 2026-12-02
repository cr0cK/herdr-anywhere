import type { KitProps } from './types';

export default function ListItem({ variant, state, props, slots }: KitProps) {
  if (variant.kind === 'section') {
    return (
      <h3 className="list-item list-item--section" data-state="default">
        {String(props.title)}
      </h3>
    );
  }
  const pressable = Boolean(props.onPress);
  const selected = state === 'selected';
  const body = (
    <>
      {selected ? (
        <span className="list-item__selected" data-icon="check" aria-hidden="true" />
      ) : null}
      {props.icon ? (
        <span className="list-item__icon" data-icon={String(props.icon)} aria-hidden="true" />
      ) : null}
      <span className="list-item__text">
        <span className="list-item__title" title={String(props.title)}>
          {String(props.title)}
        </span>
        {props.subtitle ? (
          <span
            className={`list-item__subtitle list-item__subtitle--${variant.subtitle ?? 'text'}`}
            title={String(props.subtitle)}
          >
            {String(props.subtitle)}
          </span>
        ) : null}
        {props.meta ? (
          <span className="list-item__meta" title={String(props.meta)}>
            {String(props.meta)}
          </span>
        ) : null}
      </span>
    </>
  );
  return (
    <div className="list-item" data-state={state}>
      <div className="list-item__row">
        {pressable ? (
          <button
            type="button"
            className="list-item__main list-item__main--pressable"
            disabled={state === 'disabled'}
            aria-current={selected ? 'true' : undefined}
          >
            {body}
          </button>
        ) : (
          <div className="list-item__main">{body}</div>
        )}
        {slots.trailing}
        {props.chevron ? (
          <span className="list-item__chevron" data-icon="chevron-right" aria-hidden="true" />
        ) : null}
      </div>
      {slots.tags ? <div className="list-item__tags">{slots.tags}</div> : null}
    </div>
  );
}

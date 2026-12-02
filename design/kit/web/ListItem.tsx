import type { KitProps } from './types';

export default function ListItem({ state, props, slots }: KitProps) {
  const press = props.onPress as { kind?: string; to?: string } | undefined;
  const disabled = state === 'disabled';
  const main = (
    <>
      {props.icon ? (
        <span className="list-item__icon" data-icon={String(props.icon)} aria-hidden="true" />
      ) : null}
      <span className="list-item__text">
        <span className="list-item__title" title={String(props.title)}>
          {String(props.title)}
        </span>
        {props.subtitle ? (
          <span className="list-item__subtitle" title={String(props.subtitle)}>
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
      {press && press.kind === 'navigate' && press.to && !disabled ? (
        <a className="list-item__main" href={press.to}>
          {main}
        </a>
      ) : press ? (
        <button type="button" className="list-item__main" disabled={disabled}>
          {main}
        </button>
      ) : (
        <div className="list-item__main">{main}</div>
      )}
      {slots.trailing ? <div className="list-item__trailing">{slots.trailing}</div> : null}
      {slots.actions ? <div className="list-item__actions">{slots.actions}</div> : null}
    </div>
  );
}

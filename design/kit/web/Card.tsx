import type { KitProps } from './types';

export default function Card({ variant, state, props, slots }: KitProps) {
  const press = props.onPress as { kind?: string; to?: string } | undefined;
  const pressable = variant.kind === 'pressable';
  const inner = (
    <>
      {props.title ? <p className="card__title">{String(props.title)}</p> : null}
      {slots.content}
    </>
  );
  if (pressable && press && press.kind === 'navigate' && press.to) {
    return (
      <a className="card card--pressable" href={press.to} data-state={state}>
        {inner}
      </a>
    );
  }
  return (
    <div className="card card--flat" data-state={state}>
      {inner}
    </div>
  );
}

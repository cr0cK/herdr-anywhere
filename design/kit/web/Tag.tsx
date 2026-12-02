import type { KitProps } from './types';

export default function Tag({ state, props }: KitProps) {
  return (
    <span className="tag" data-state={state}>
      {props.icon ? (
        <span className="tag__icon" data-icon={String(props.icon)} aria-hidden="true" />
      ) : null}
      {String(props.label)}
    </span>
  );
}

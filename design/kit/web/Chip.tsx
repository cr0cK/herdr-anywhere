import type { KitProps } from './types';

export default function Chip({ variant, state, props }: KitProps) {
  const kind = variant?.kind === 'filter' ? 'filter' : 'tag';
  const icon = props.icon ? (
    <span className="chip__icon" data-icon={String(props.icon)} aria-hidden="true" />
  ) : null;

  if (kind === 'tag') {
    return (
      <span className="chip" data-kind="tag" data-state={state}>
        {icon}
        {String(props.label)}
      </span>
    );
  }

  return (
    <button
      type="button"
      className="chip"
      data-kind="filter"
      data-state={state}
      aria-pressed={state === 'selected'}
      disabled={state === 'disabled'}
    >
      {icon}
      {String(props.label)}
    </button>
  );
}

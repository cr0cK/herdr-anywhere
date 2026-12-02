import type { KitProps } from './types';

const KINDS = ['info', 'success', 'warning', 'danger'];

export default function Status({ props }: KitProps) {
  const kind = KINDS.includes(String(props.kind)) ? String(props.kind) : 'info';
  return (
    <span className={`status status--${kind}`}>
      <span className="status__icon" data-icon={String(props.icon)} aria-hidden="true" />
      {String(props.label)}
    </span>
  );
}

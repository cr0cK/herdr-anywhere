import type { KitProps } from './types';

export default function Status({ props }: KitProps) {
  const tone = String(props.tone ?? 'neutral');
  return (
    <span className="status" data-tone={tone}>
      <span className="status__icon" data-icon={String(props.icon)} aria-hidden="true" />
      <span className="status__label">{String(props.label)}</span>
    </span>
  );
}

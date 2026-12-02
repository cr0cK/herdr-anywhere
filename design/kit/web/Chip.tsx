import type { KitProps } from './types';

const TONE_ICON: Record<string, string> = {
  info: 'info',
  success: 'success',
  warning: 'warning',
  error: 'error',
  running: 'running',
  blocked: 'blocked',
  idle: 'idle',
};

export default function Chip({ variant, state, props }: KitProps) {
  const tone = String(props.tone ?? 'neutral');
  const iconName = props.icon ? String(props.icon) : TONE_ICON[tone];
  const content = (
    <>
      {iconName ? <span className="chip__icon" data-icon={iconName} aria-hidden="true" /> : null}
      <span className="chip__label">{String(props.label)}</span>
    </>
  );

  if (variant.kind === 'action') {
    const press = props.onPress as { kind?: string; to?: string } | undefined;
    if (press && press.kind === 'navigate' && press.to && state !== 'disabled') {
      return (
        <a
          className="chip chip--action"
          href={press.to}
          data-state={state}
          data-tone={tone}
          aria-current={state === 'selected' ? 'page' : undefined}
        >
          {content}
        </a>
      );
    }
    return (
      <button
        type="button"
        className="chip chip--action"
        data-state={state}
        data-tone={tone}
        aria-pressed={state === 'selected'}
        disabled={state === 'disabled'}
      >
        {content}
      </button>
    );
  }

  return (
    <span className="chip chip--display" data-state={state} data-tone={tone}>
      {content}
    </span>
  );
}

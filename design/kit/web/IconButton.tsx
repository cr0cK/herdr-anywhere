import type { KitProps } from './types';

export default function IconButton({ variant, state, props }: KitProps) {
  const visible = variant.label === 'visible';
  const pressed = state === 'pressed';
  // a navigate action is rendered as a link, which does not support aria-pressed
  const action = props.onPress as { kind?: string } | undefined;
  const isLink = action?.kind === 'navigate';
  return (
    <button
      type="button"
      className="icon-button"
      aria-label={String(props.label)}
      aria-pressed={isLink ? undefined : pressed}
      aria-current={isLink && pressed ? 'page' : undefined}
      data-state={state}
      data-label={visible ? 'visible' : 'hidden'}
      disabled={state === 'disabled'}
    >
      <span className="icon-button__icon" data-icon={String(props.icon)} aria-hidden="true" />
      {visible ? (
        <span className="icon-button__label" aria-hidden="true">
          {String(props.label)}
        </span>
      ) : null}
    </button>
  );
}

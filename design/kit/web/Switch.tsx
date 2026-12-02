import type { KitProps } from './types';

export default function Switch({ state, props }: KitProps) {
  const on = props.value === true;
  const disabled = state === 'disabled';
  return (
    <div
      className="switch"
      data-state={state}
      data-on={on ? 'true' : 'false'}
      role="switch"
      aria-checked={on}
      aria-label={String(props.label)}
      aria-disabled={disabled}
      tabIndex={disabled ? -1 : 0}
    >
      <span className="switch__label">{String(props.label)}</span>
      <span className="switch__value">{on ? 'On' : 'Off'}</span>
      <span className="switch__track">
        <span className="switch__thumb" />
      </span>
    </div>
  );
}

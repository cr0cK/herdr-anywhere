import type { KitProps } from './types';

export default function Switch({ state, props }: KitProps) {
  const on = props.value === true;
  return (
    <button
      type="button"
      role="switch"
      className="switch"
      aria-checked={on}
      data-state={state}
      data-on={on ? 'true' : 'false'}
      disabled={state === 'disabled'}
    >
      <span className="switch__label">{String(props.label)}</span>
      <span className="switch__value">{on ? 'On' : 'Off'}</span>
      <span className="switch__track" aria-hidden="true">
        <span className="switch__thumb" />
      </span>
    </button>
  );
}

import type { KitProps } from './types';

export default function Segmented({ state, props }: KitProps) {
  const options = String(props.options ?? '')
    .split(',')
    .map((option) => option.trim())
    .filter((option) => option.length > 0);
  const value = String(props.value ?? '');
  const disabled = state === 'disabled';

  return (
    <div
      className="segmented"
      role="radiogroup"
      aria-label={String(props.label)}
      data-state={state}
    >
      {options.map((option) => {
        const selected = option === value;
        return (
          <button
            key={option}
            type="button"
            role="radio"
            className="segmented__segment"
            aria-checked={selected}
            data-selected={selected ? 'true' : 'false'}
            disabled={disabled}
          >
            {selected ? (
              <span className="segmented__icon" data-icon="check" aria-hidden="true" />
            ) : null}
            {option}
          </button>
        );
      })}
    </div>
  );
}

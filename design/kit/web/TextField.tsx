import { useId, useState } from 'react';
import type { KitProps } from './types';

export default function TextField({ variant, state, props, slots }: KitProps) {
  const id = useId();
  const helperId = `${id}-helper`;
  const area = variant.format === 'area';
  const type = String(props.type ?? 'text');
  const password = !area && type === 'password';
  const [shown, setShown] = useState(false);
  const disabled = state === 'disabled';
  const invalid = state === 'error';
  const hasHelper = Boolean(props.helper);
  const common = {
    id,
    className: 'text-field__input',
    defaultValue: props.value === undefined ? undefined : String(props.value),
    placeholder: props.placeholder === undefined ? undefined : String(props.placeholder),
    disabled,
    'aria-invalid': invalid || undefined,
    'aria-describedby': hasHelper ? helperId : undefined,
    spellCheck: variant.format === 'single' ? undefined : false,
    autoComplete: password ? 'off' : undefined,
  };

  return (
    <div
      className="text-field"
      data-state={state}
      data-format={String(variant.format ?? 'single')}
    >
      <label className="text-field__label" htmlFor={id}>
        {String(props.label)}
      </label>
      <div className="text-field__control">
        {area ? (
          <textarea {...common} rows={6} />
        ) : (
          <input
            {...common}
            type={password && shown ? 'text' : type}
            inputMode={type === 'number' ? 'numeric' : undefined}
          />
        )}
        {password ? (
          <button
            type="button"
            className="text-field__toggle"
            aria-label={shown ? 'Hide' : 'Show'}
            aria-pressed={shown}
            disabled={disabled}
            onClick={() => setShown(!shown)}
          >
            <span
              className="text-field__icon"
              data-icon={shown ? 'eye-off' : 'eye'}
              aria-hidden="true"
            />
          </button>
        ) : null}
      </div>
      {hasHelper ? (
        <span className="text-field__helper" id={helperId}>
          {String(props.helper)}
        </span>
      ) : null}
      {slots.error}
    </div>
  );
}

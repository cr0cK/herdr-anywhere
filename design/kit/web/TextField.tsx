import { useId } from 'react';
import type { KitProps } from './types';

export default function TextField({ variant, state, props, slots }: KitProps) {
  const id = useId();
  const helperId = `${id}-helper`;
  const multiline = variant.lines === 'multi';
  const mono = variant.font === 'mono';
  const disabled = state === 'disabled';
  const value = props.value === undefined ? undefined : String(props.value);
  const placeholder = props.placeholder === undefined ? undefined : String(props.placeholder);
  const describedBy = props.helper ? helperId : undefined;
  const invalid = slots.error ? true : undefined;
  const common = {
    id,
    className: 'text-field__input',
    defaultValue: value,
    placeholder,
    disabled,
    'aria-describedby': describedBy,
    'aria-invalid': invalid,
  };

  return (
    <div
      className={`text-field text-field--${multiline ? 'multi' : 'single'} text-field--${mono ? 'mono' : 'sans'}`}
      data-state={state}
    >
      <label className="text-field__label" htmlFor={id}>
        {String(props.label)}
      </label>
      <div className="text-field__box">
        {multiline ? (
          <textarea {...common} rows={Number(props.rows ?? 6)} spellCheck={false} />
        ) : (
          <input
            {...common}
            type={String(props.type ?? 'text')}
            spellCheck={mono || props.type === 'password' ? false : undefined}
            autoCapitalize={mono ? 'none' : undefined}
            autoCorrect={mono ? 'off' : undefined}
          />
        )}
        {slots.action ? <div className="text-field__action">{slots.action}</div> : null}
      </div>
      {props.helper ? (
        <span className="text-field__helper" id={helperId}>
          {String(props.helper)}
        </span>
      ) : null}
      {slots.error}
    </div>
  );
}

import type { KitProps } from './types';

export default function KeyValue({ variant, state, props, slots }: KitProps) {
  return (
    <div className="key-value" data-state={state} data-value={variant.value ?? 'text'}>
      <dl className="key-value__pair">
        <dt className="key-value__label">{String(props.label)}</dt>
        <dd className="key-value__value">{String(props.value)}</dd>
      </dl>
      {slots.action}
    </div>
  );
}

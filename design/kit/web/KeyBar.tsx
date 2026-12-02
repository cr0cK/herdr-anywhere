import type { KitProps } from './types';

export default function KeyBar({ variant, props, slots }: KitProps) {
  return (
    <div
      className="key-bar"
      role="toolbar"
      aria-label={String(props.label)}
      data-kind={variant.kind}
    >
      {slots.keys}
    </div>
  );
}

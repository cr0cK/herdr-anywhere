import type { KitProps } from './types';
import IconButton from './IconButton';

export default function CodeBlock({ state, props }: KitProps) {
  const label = props.label ? String(props.label) : null;
  return (
    <div className="code-block" data-state={state}>
      {label ? <span className="code-block__label">{label}</span> : null}
      <div className="code-block__body">
        <pre className="code-block__text" tabIndex={0}>
          <code>{String(props.value)}</code>
        </pre>
        {props.copyable ? (
          <span className="code-block__copy">
            <IconButton
              variant={{ kind: 'ghost' }}
              state="default"
              props={{
                icon: 'copy',
                label: label ? `Copy ${label}` : 'Copy',
                onPress: props.onCopy,
              }}
              slots={{}}
            />
          </span>
        ) : null}
      </div>
    </div>
  );
}

import type { KitProps } from './types';

export default function Terminal({ variant, state, props }: KitProps) {
  const mode = variant.mode ?? 'preview';
  const text = props.text ? String(props.text) : '';
  const notice = props.notice ? String(props.notice) : '';
  const columns = props.columns ? String(props.columns) : undefined;
  const showNotice = notice !== '' && (state === 'error' || state === 'closed' || state === 'loading');
  return (
    <section
      className={`terminal terminal--${mode}`}
      data-state={state}
      data-columns={columns}
      aria-label={props.label ? String(props.label) : 'Terminal output'}
      aria-busy={state === 'loading' ? true : undefined}
    >
      <pre className="terminal__output" tabIndex={0}>
        {text}
      </pre>
      {props.prompt ? <p className="terminal__prompt">{String(props.prompt)}</p> : null}
      {showNotice ? (
        <p className="terminal__notice" role={state === 'error' ? 'alert' : 'status'}>
          {notice}
        </p>
      ) : null}
    </section>
  );
}

import type { KitProps } from './types';

const PREVIEW_LINES = 4;

export default function Terminal({ variant, state, props }: KitProps) {
  const form = variant.form === 'full' ? 'full' : 'preview';
  const label = String(props.label);
  const raw = props.raw === true;
  const all = typeof props.lines === 'string' && props.lines.length > 0 ? props.lines.split('\n') : [];
  const shown = form === 'preview' ? all.slice(-PREVIEW_LINES) : all;
  const prompt = typeof props.prompt === 'string' ? props.prompt : undefined;

  const body =
    state === 'error' ? (
      <span className="terminal__notice">Preview unavailable</span>
    ) : (
      <>
        {shown.length > 0 ? <span className="terminal__lines">{shown.join('\n')}</span> : null}
        {prompt !== undefined && state === 'live' ? (
          <span className="terminal__prompt">
            {prompt}
            <span className="terminal__cursor" aria-hidden="true" />
          </span>
        ) : null}
        {state === 'closed' ? <span className="terminal__notice">Pane closed</span> : null}
      </>
    );

  const tag = raw ? <span className="terminal__raw">RAW</span> : null;
  const meta =
    typeof props.meta === 'string' && props.meta.length > 0 ? (
      <span className="terminal__meta">{props.meta}</span>
    ) : null;
  const footer =
    typeof props.footer === 'string' && props.footer.length > 0 ? (
      <span className="terminal__footer">{props.footer}</span>
    ) : null;

  if (form === 'preview') {
    return (
      <button type="button" className="terminal terminal--preview" data-state={state} aria-label={label}>
        {tag}
        {meta}
        {body}
        {footer}
      </button>
    );
  }

  return (
    <div className="terminal terminal--full" data-state={state}>
      {tag}
      {meta}
      <div className="terminal__scroll" role="log" tabIndex={0} aria-label={label}>
        {body}
      </div>
      {footer}
    </div>
  );
}

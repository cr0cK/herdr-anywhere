import type { KitProps } from './types';

export default function SectionHeader({ state, props, slots }: KitProps) {
  const collapsed = state === 'collapsed';
  const hasCount = props.count !== undefined && props.count !== null && props.count !== '';
  const main = (
    <>
      <span className="section-header__label" title={String(props.label)}>
        {String(props.label)}
      </span>
      {hasCount ? <span className="section-header__count">{String(props.count)}</span> : null}
      {props.collapsible ? (
        <span
          className="section-header__chevron"
          data-icon={collapsed ? 'chevron-right' : 'chevron-down'}
          aria-hidden="true"
        />
      ) : null}
    </>
  );
  return (
    <div className="section-header" data-state={state}>
      {props.collapsible ? (
        <button
          type="button"
          className="section-header__main section-header__main--toggle"
          aria-expanded={!collapsed}
        >
          {main}
        </button>
      ) : (
        <div className="section-header__main" role="heading" aria-level={2}>
          {main}
        </div>
      )}
      {slots.actions ? <div className="section-header__actions">{slots.actions}</div> : null}
    </div>
  );
}

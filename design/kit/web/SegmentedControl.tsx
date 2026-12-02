import type { KitProps } from './types';

export default function SegmentedControl({ slots }: KitProps) {
  return (
    <div className="segmented-control" role="group">
      {slots.segments}
    </div>
  );
}

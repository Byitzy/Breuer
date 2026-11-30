import { Suspense } from "react";
import { EventsView } from "@/components/events/EventsView";
import { Spinner } from "@/components/ui";

// The page reads `?id=` in the browser; navigating here is allowed to wait for it.
export const instant = false;

export default function EventsPage() {
  return (
    <Suspense fallback={<Spinner />}>
      <EventsView />
    </Suspense>
  );
}

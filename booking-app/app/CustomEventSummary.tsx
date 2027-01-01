import { BOOKING_TIME_ZONE } from "./booking-rules";
import { serviceWindow, type CustomEventDetails } from "./custom-event";

const eastern = new Intl.DateTimeFormat("en-US", {
  timeZone: BOOKING_TIME_ZONE,
  month: "short", day: "numeric", year: "numeric",
  hour: "numeric", minute: "2-digit", timeZoneName: "short",
});

export function CustomEventSummary({ event, guests, holdExpiresAt }: {
  event: CustomEventDetails;
  guests: number | string;
  holdExpiresAt?: string;
}) {
  return (
    <section className="portal-card" aria-label="Event details" style={{ overflowWrap: "anywhere" }}>
      {event.celebrants?.length ? <h2>Celebrating {event.celebrants.join(" & ")}</h2> : null}
      <h2>{event.type} · {guests} {Number(guests) === 1 ? "guest" : "guests"}</h2>
      <p><strong>{serviceWindow(event)}</strong> · Venue local time</p>
      <h3>Included services</h3>
      <p style={{ whiteSpace: "pre-wrap" }}>{event.inclusions}</p>
      {event.priceTerms && <>
        <h3>Pricing terms</h3>
        <p style={{ whiteSpace: "pre-wrap" }}>{event.priceTerms}</p>
      </>}
      {holdExpiresAt && <aside>
        <strong>Temporary hold deadline</strong>{" "}
        <time dateTime={holdExpiresAt}>{eastern.format(new Date(holdExpiresAt))}</time>
        <p>After this deadline the date is subject to availability. The booking is confirmed once the agreement is complete and Shopify verifies payment.</p>
      </aside>}
    </section>
  );
}

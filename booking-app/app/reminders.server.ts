import { includedTaxCents, taxRateLabel } from "./included-tax";
import db from "./db.server";
import { details } from "./booking.server";
import { parseConfig } from "./booking-rules";
export async function reminderDrafts(shop: string) {
  const s = await db.bookingSettings.findUniqueOrThrow({ where: { shop } }),
    c = parseConfig(s.configJson);
  const bookings = await db.weddingBooking.findMany({
    where: { shop, status: "confirmed" },
  });
  return bookings
    .filter((b) => b.totalCents > b.paidCents && b.balanceDueDate)
    .flatMap((b) =>
      c.reminderOffsets.map((offset) => {
        const booking = details(b);
        const d = new Date(b.balanceDueDate + "T00:00:00Z");
        d.setUTCDate(d.getUTCDate() - offset);
        const sendDate = d.toISOString().slice(0, 10),
          format = new Intl.NumberFormat("en", { style: "currency", currency: booking.currency });
        const money = (cents: number) => format.format(cents / 100);
        const remaining = money(b.totalCents - b.paidCents);
        const rate = booking.customEvent?.includedTaxBps;
        const tax = rate ? includedTaxCents(b.totalCents, rate) : 0;
        const taxNote = rate
          ? "Service before tax · " + money(b.totalCents - tax) + "\nSales tax (" + taxRateLabel(rate) + ") · " + money(tax) + "\nTotal including tax · " + money(b.totalCents)
          : "Shopify shows any additional tax at checkout.";
        return {
          id: b.id + ":" + b.balanceDueDate + ":" + offset,
          bookingId: b.id,
          customer: b.customerName,
          email: b.customerEmail,
          sendDate,
          ready: sendDate <= new Date().toISOString().slice(0, 10),
          subject: booking.customEvent ? "Your Atelier Elunora event balance" : "Your Atelier Elunora wedding balance",
          text: `Hello ${b.customerName},\n\nYour ${booking.customEvent ? "event" : "wedding"} date is ${b.weddingDate}. Your remaining booking amount is ${remaining}, due ${b.balanceDueDate}.\n\n${taxNote}\n\nPlease use your private booking link to pay securely through Shopify.\n\nWarmly,\nAtelier Elunora`,
        };
      }),
    );
}

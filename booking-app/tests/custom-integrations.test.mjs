import assert from "node:assert/strict";
import test from "node:test";
import {build} from "esbuild";

const customEvent = {
  type: "Birthday",
  name: "Sam, Alex & Zoë",
  start: "17:00",
  end: "22:00",
  durationMinutes: 300,
  inclusions: "PRIVATE-INCLUSIONS",
  priceTerms: "PRIVATE-TERMS",
  holdMinutes: 1440,
};
const booking = {
  id: "synthetic-calendar",
  shop: "test",
  customerName: "Test signer",
  venue: "Test venue",
  status: "confirmed",
  weddingDate: "2035-01-23",
  detailsJson: JSON.stringify({customEvent, portalHash: "PRIVATE-LINK"}),
};

const bundle = await build({
  stdin: {
    contents: `
      export * from "./app/google-calendar";
      export {loader as download} from "./app/routes/calendar.$id";
      export {loader as feed} from "./app/routes/calendar-feed.$shop";
    `,
    resolveDir: process.cwd(),
  },
  bundle: true, format: "esm", platform: "node", write: false,
  plugins: [{
    name: "calendar-fixture",
    setup(builder) {
      builder.onResolve({filter: /\/(db|booking|shopify)\.server$/}, () => ({
        path: "calendar-data", namespace: "fixture",
      }));
      builder.onLoad({filter: /.*/, namespace: "fixture"}, () => ({
        contents: `
          const booking = ${JSON.stringify(booking)};
          export const portalBooking = async () => booking;
          export const authenticate = {admin: async () => ({session: {shop: booking.shop}})};
          export const hash = () => "a".repeat(64);
          export default {
            bookingSettings: {findUnique: async () => ({
              shop: booking.shop,
              configJson: JSON.stringify({calendarFeed: {hash: hash(), expiresAt:"2099-01-01"}}),
            })},
            weddingBooking: {findMany: async () => [booking], findFirst: async () => booking},
          };
        `,
      }));
    },
  }],
});
const {calendarEvent, calendarFingerprint, download, feed} = await import(
  "data:text/javascript;base64," + Buffer.from(bundle.outputFiles[0].text).toString("base64")
);

test("Google keeps the all-day reservation with the service window in the label", () => {
  const event = calendarEvent(booking);
  assert.match(event.summary, /Birthday · Sam, Alex & Zoë.*5:00 PM.*10:00 PM/i);
  assert.equal(event.start.date, "2035-01-23");
  assert.equal(event.end.date, "2035-01-24");
  assert.doesNotMatch(JSON.stringify(event), /PRIVATE-|wedding/i);
  const rebooked = {
    ...booking, detailsJson: JSON.stringify({customEvent: {...customEvent, start:"20:00", end:"01:00"}}),
  };
  assert.equal(calendarEvent(rebooked).id, event.id);
  assert.match(calendarEvent(rebooked).summary, /next day/i);
  assert.notEqual(calendarFingerprint(rebooked), calendarFingerprint(booking));
  const legacy = {...booking, detailsJson: "{}"};
  assert.equal(calendarEvent(legacy).summary, "Atelier Elunora · Test signer");
  assert.equal(calendarFingerprint(legacy), calendarFingerprint({...legacy, detailsJson: undefined}));
});

test("the private download and the feed show the same escaped event without private terms", async () => {
  const request = new Request("https://example.invalid/calendar?token=" + "b".repeat(64));
  const args = {request, params: {id: booking.id, shop: booking.shop}};
  for (const response of [await download(args), await feed(args)]) {
    assert.equal(response.status, 200);
    const file = (await response.text()).replaceAll("\r\n ", "");
    assert.match(file, /SUMMARY:Atelier Elunora · Birthday · Sam\\, Alex & Zoë.*5:00 PM.*10:00 PM/i);
    assert.match(file, /DTSTART;VALUE=DATE:20350123/);
    assert.match(file, /STATUS:CONFIRMED\r\nEND:VEVENT\r\nEND:VCALENDAR/);
    assert.doesNotMatch(file, /PRIVATE-|wedding/i);
  }
});

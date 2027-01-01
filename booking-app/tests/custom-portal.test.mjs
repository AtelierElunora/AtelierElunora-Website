import assert from "node:assert/strict";
import process from "node:process";
import { createRequire } from "node:module";
import test from "node:test";
import { build } from "esbuild";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { createStaticHandler, createStaticRouter, StaticRouterProvider } from "react-router";

// Render the real portal, agreement, and router with no database or Shopify connection.
const { outputFiles } = await build({
  stdin: {
    contents: `
      export { default as Component, loader, action } from "./app/routes/portal.$id.tsx";
      export { default as Owner, loader as ownerLoader, action as ownerAction } from "./app/routes/app.booking.$id.tsx";
      export { bookingEmail } from "./app/booking-email";
      export { refreshContract } from "./app/booking-contract.server";
    `,
    resolveDir: process.cwd(),
  },
  bundle: true, platform: "node", format: "cjs", packages: "external", jsx: "automatic", write: false,
  external: ["../booking.server", "../db.server", "../shopify.server", "../payment.server", "../google-calendar.server", "../CalendarDownload"],
});
const require = createRequire(import.meta.url);
const empty = { findMany: async () => [] };
const module = { exports: {} };
const booking = {
  id: "sample", shop: "sample.invalid", weddingDate: "2031-06-07", venue: "Test Hall",
  customerName: "Sample Client", customerEmail: "test@example.invalid",
  totalCents: 174500, balanceDueDate: "2031-05-31",
};
const event = {
  type: "Birthday", name: "Sam & Jo <Party>", celebrants: ["Alex", "Zoë"], start: "17:00", end: "22:00",
  durationMinutes: 300, inclusions: "Custom artwork and travel",
  priceTerms: "Over 200 guests requires a new quote.", holdMinutes: 1440,
};
let record, address, validatedOrigin;
const stubs = {
  "../db.server": { bookingEvent: empty, bookingPayment: empty, weddingBooking: { findFirstOrThrow: async () => record } },
  "../google-calendar.server": { calendarStatus: async () => ({ connected: false }) },
  "../CalendarDownload": { CalendarDownload: () => null },
  "../booking.server": {
    portalBooking: async () => record, details: b => JSON.parse(b.detailsJson),
    requireOrigin: () => { validatedOrigin = true; },
    updateBooking: async () => {},
    completeCustomerAddress: async (_shop, _id, form) => { address = form.get("contract_mailingAddress"); },
  },
  "../shopify.server": {
    unauthenticated: { admin: async () => ({ admin: {} }) },
    authenticate: { admin: async () => ({ session: { shop: booking.shop } }) },
  },
  "../payment.server": { invoice: async () => "https://checkout.example.invalid/" },
};
new Function("require", "module", "exports", outputFiles[0].text)(
  name => stubs[name] || require(name), module, module.exports,
);
const { Component, loader, action, Owner, ownerLoader, ownerAction, bookingEmail, refreshContract } = module.exports;
const handler = createStaticHandler([
  { path: "/portal/:id", Component, loader, action },
  { path: "/app/booking/:id", Component: Owner, loader: ownerLoader, action: ownerAction },
]);

async function portal({ custom = true, hasAddress = true, signed = false, countersigned = false, status = "hold", full = true, percent = 30, adjustedTotal, form, owner = false } = {}) {
  const details = {
    customEvent: custom ? event : undefined, guests: 190, phone: "5551230000", currency: "USD",
    prepaymentPercent: percent, holdExpiresAt: "2031-01-02T18:00:00.000Z", portalHash: "private-internal-only",
    agreement: {
      signatureRequired: true, text: "Sample terms", preparedAt: "2031-01-01T18:00:00.000Z",
      fields: { mailingAddress: hasAddress ? "1 Test Street" : "" },
      eventTemplate: {
        enabled: true, providerLegalName: "Example Studio", providerAddress: "2 Test Street",
        providerPhone: "5551230001", providerEmail: "owner@example.invalid", backupDeletionPeriod: "60 days",
      },
    },
  };
  if (!full) delete details.agreement.eventTemplate;
  record = { ...booking, status, paidCents: status === "confirmed" ? 52350 : 0 };
  if (adjustedTotal) {
    record.totalCents = adjustedTotal;
    details.adjustmentPaidCents = record.paidCents;
  }
  const contract = refreshContract(record, details);
  if (signed) {
    details.agreement.acceptedAt = "2031-01-01T18:00:00Z";
    contract.signature = { name: "Sample Client", signedAt: details.agreement.acceptedAt, documentHash: contract.hash };
    if (countersigned) contract.providerSignature = { ...contract.signature, name: "Sample Owner" };
  }
  record.detailsJson = JSON.stringify(details);
  const url = owner ? "https://example.invalid/app/booking/sample" : "https://example.invalid/portal/sample?token=fixture";
  const request = new Request(url,
    form ? { method: "POST", body: new URLSearchParams(form) } : undefined);
  const context = await handler.query(request);
  const router = createStaticRouter(handler.dataRoutes, context);
  assert.equal(context.errors, null);
  if (!owner) {
    assert.equal(Object.values(context.loaderHeaders)[0].get("cache-control"), "no-store");
    assert.equal(Object.values(context.loaderHeaders)[0].get("referrer-policy"), "no-referrer");
    assert.doesNotMatch(JSON.stringify(context.loaderData), /private-internal-only/);
  }
  return renderToStaticMarkup(createElement(StaticRouterProvider, { context, router, hydrate: false }));
}

test("custom portal collects missing address before signing and protects quoted fields", async () => {
  const html = await portal({ hasAddress: false });
  assert.match(html, /Sam &amp; Jo &lt;Party&gt;/);
  assert.match(html, /5:00 PM – 10:00 PM \(5 hours\)/);
  assert.match(html, /Custom artwork and travel/);
  assert.match(html, /Celebrating Alex &amp; Zoë/);
  assert.match(html, /Over 200 guests requires a new quote/);
  assert.match(html, /Temporary hold deadline/);
  assert.match(html, /30% retainer · \$523\.50/);
  assert.match(html, /\$1,221\.50 after the retainer/);
  assert.match(html, /name="contract_mailingAddress"/);
  assert.match(html, /action="\/portal\/sample\?token=fixture"/);
  assert.doesNotMatch(html, /name="(signatureName|venue|venueContact|finalGuests|kind)"|wedding/i);
  await portal({ form: { op: "complete_address", contract_mailingAddress: "1 Test Street" } });
  assert.equal(address, "1 Test Street");
  assert.match(await portal(), /name="signatureName"/);
});

test("payment is available on the same portal only after countersignature", async () => {
  const pending = await portal({ signed: true });
  assert.match(pending, /Reopen this same private link/);
  assert.match(pending, /Check signature status/);
  assert.doesNotMatch(pending, /name="kind"|name="signatureName"/);
  const blocked = await portal({ signed: true, form: { op: "invoice", kind: "prepayment" } });
  assert.match(blocked, /All required signatures must be saved/);
  assert.doesNotMatch(blocked, /Continue to secure Shopify checkout/);
  const both = { signed: true, countersigned: true };
  const open = await portal(both);
  assert.match(open, /Pay 30% retainer · \$523\.50/);
  assert.match(open, /Pay in full · \$1,745\.00/);
  const checkout = await portal({ ...both, form: { op: "invoice", kind: "prepayment" } });
  assert.match(checkout, /https:\/\/checkout\.example\.invalid\//);
  const confirmed = await portal({ ...both, status: "confirmed" });
  assert.match(confirmed, /Booking confirmed/);
  assert.match(confirmed, /Pay remaining balance · \$1,221\.50/);
  assert.doesNotMatch(confirmed, /Temporary hold deadline|wedding/i);
});

test("a short agreement with a 100% payment setting has only one checkout option", async () => {
  const html = await portal({ signed: true, full: false, percent: 100 });
  assert.match(html, /Pay in full · \$1,745\.00/);
  assert.doesNotMatch(html, /value="prepayment"|Check signature status/);
});

test("a revised agreement credits the first payment, even when no balance remains", async () => {
  const revision = { status: "confirmed", adjustedTotal: 52350 };
  const changed = await portal(revision);
  assert.match(changed, /Please complete the revised agreement/);
  assert.doesNotMatch(changed, /name="kind"|Payment becomes available|Your date is confirmed after payment/);
  const waiting = await portal({ ...revision, signed: true });
  assert.doesNotMatch(waiting, /name="kind"|Payment becomes available|Your date is confirmed after payment/);
  const signed = await portal({ ...revision, signed: true, countersigned: true });
  assert.match(signed, /Paid in full/);
  assert.doesNotMatch(signed, /name="kind"/);
  const balance = await portal({ ...revision, signed: true, countersigned: true, adjustedTotal: 204500 });
  assert.match(balance, /Pay remaining balance · \$1,521\.50/);
  assert.doesNotMatch(balance, /value="prepayment"/);
});

test("owner view has one price revision form and no invoice actions before countersigning", async () => {
  const pending = await portal({ owner: true, signed: true });
  assert.match(pending, /Revise names, guest count or price/);
  assert.match(pending, /name="celebrant1"[^>]*value="Alex"/);
  assert.match(pending, /name="celebrant2"[^>]*value="Zoë"/);
  assert.match(pending, /Apply provider signature/);
  assert.match(pending, /Replace private customer link/);
  assert.doesNotMatch(pending, /name="(contract_eventName|contract_serviceEnd|finalGuests)"|Create retainer invoice/);
  validatedOrigin = false;
  const ready = await portal({ owner: true, signed: true, countersigned: true, form: { op: "revise_custom_price" } });
  assert.equal(validatedOrigin, true);
  assert.match(ready, /Create retainer invoice/);
});

test("standard booking keeps its wedding copy and editable details", async () => {
  const html = await portal({ custom: false });
  assert.match(html, /YOUR PRIVATE WEDDING STUDIO/);
  assert.match(html, /name="venue"/);
  assert.match(html, /name="finalGuests"/);
  assert.doesNotMatch(html, /Temporary hold deadline/);
});

test("custom confirmations and balance messages show escaped service details and event language", () => {
  for (const kind of ["confirmation", "balance"]) {
    const b = { ...booking, paidCents: 52350, status: "confirmed" };
    const link = "https://example.invalid/portal/sample";
    const content = bookingEmail(kind, b, { currency: "USD", customEvent: event }, link);
    assert.doesNotMatch(JSON.stringify(content), /wedding/i);
    assert.match(content.html, /Sam &amp; Jo &lt;Party&gt;/);
    assert.match(content.html, /Alex &amp; Zoë/);
    assert.match(content.plainText, /5:00 PM – 10:00 PM \(5 hours\)/);
    assert.match(bookingEmail(kind, b, { currency: "USD" }, link).subject, /wedding/);
  }
});

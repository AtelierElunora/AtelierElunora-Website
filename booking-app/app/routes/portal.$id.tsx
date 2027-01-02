import { includedTaxCents, taxRateLabel } from "../included-tax";
import { CustomEventSummary } from "../CustomEventSummary";
import type { CustomEventDetails } from "../custom-event";
import { keepsakeLineTotal, type KeepsakeItem } from "../wedding-keepsakes";
import {type BookingContract, contractReadyForPayment} from "../booking-contract";
import { useEffect, useRef } from "react";
import {ContractCopy,ContractSigning} from "../BookingContract";
import { WeddingKeepsakes } from "../WeddingKeepsakes";
import {currentContract} from "../booking-contract.server";
import type { ActionFunctionArgs, LoaderFunctionArgs } from "react-router";
import { data, Form, useActionData, useLoaderData, useNavigation, useRevalidator } from "react-router";
import {
  details,
  acceptQuote,
  requestBookingChange,
  completeCustomerAddress,
  portalBooking,
  requireOrigin,
  updateBooking,
  signBookingContract,
} from "../booking.server";
import db from "../db.server";
import { unauthenticated } from "../shopify.server";
import { invoice, refreshBookingPayments } from "../payment.server";
import { percentAmount } from "../booking-rules";
const eventDate = (value: string) => new Date(value + "T12:00:00Z").toLocaleDateString(
  "en-US", {month:"long", day:"numeric", year:"numeric", timeZone:"UTC"},
);
export const headers = () => ({
  "Cache-Control": "no-store",
  "Referrer-Policy": "no-referrer",
});
const privateHeaders = {
  "Cache-Control": "no-store",
  "Referrer-Policy": "no-referrer",
};
export async function loader({ request, params }: LoaderFunctionArgs) {
  const t = new URL(request.url).searchParams.get("token") || "",
    b = await portalBooking(params.id!, t);
  const d = details(b);
  const keepsakeReceipts: Record<string, {captured: boolean; creditCents: number}> = d.keepsakeReceipts || {};
  const safeBooking = {
    ...b,
    detailsJson: JSON.stringify(
      Object.fromEntries(
        [
          "changeRequest",
          "quoteReview",
          "phone",
          "preferredStartTime",
          "customerNotes",
          "paymentChoice",
          "venueContact",
          "setupTime",
          "finalGuests",
          "guests",
          "artworkNotes",
          "accessNotes",
        ].map((k) => [k, d[k] || ""]),
      ),
    ),
  };
  const events = await db.bookingEvent.findMany({
    where: {
      shop: b.shop,
      bookingId: b.id,
      kind: {
        in: ["payment", "details", "customer_message", "reschedule", "cancel", "customer_change", "approve_change", "decline_change", "offer_quote", "quote"],
      },
    },
    orderBy: { createdAt: "desc" },
  });
  const payments = await db.bookingPayment.findMany({
    where: { shop: b.shop, bookingId: b.id },
    select: {
      id: true,
      kind: true,
      receivedCents: true,
      refundedCents: true,
      orderUpdatedAt: true,
    },
    orderBy: { createdAt: "asc" },
  });
  return data(
    {
      payments,
      booking: safeBooking,
      terms: {
        customEvent: (d.customEvent || null) as CustomEventDetails | null,
        holdExpiresAt: d.customEvent && b.status === "hold" ? d.holdExpiresAt : undefined,
        keepsakes:d.keepsakes || null,
        keepsakeReceipts,
        keepsakesDue:d.keepsakes?.items?.length && !Object.values(keepsakeReceipts).some(r=>r.captured) ? d.keepsakes.subtotalCents : 0,
        currency: d.currency,
        percent: d.prepaymentPercent,
        agreement: d.agreement,
        contract: currentContract(b,d),
        contractHistory: d.agreement?.contractHistory || [],
        package: d.package,
        addons: d.addons,
        checklist: d.checklist,
        changePolicy:d.changePolicy || {enabled:false,cutoffDays:30},
        quoteReview:d.quoteReview,
      },
      token: t,
      events,
    },
    { headers: privateHeaders },
  );
}
export async function action({ request, params }: ActionFunctionArgs) {
  requireOrigin(request);
  const t = new URL(request.url).searchParams.get("token") || "",
    b = await portalBooking(params.id!, t),
    f = await request.formData();
  try {
    const op = f.get("op");
    if (op === "accept_date") {
      await updateBooking(b.shop,b.id,"accept_date",f,true);
      return data({success:"Your new date is confirmed."},{headers:privateHeaders});
    }
    if (op === "change") {
      await requestBookingChange(b.shop,b.id,f);
      return data({success:"Request saved. Your current date remains reserved until Atelier Elunora reviews it."},{headers:privateHeaders});
    }
    if (op === "accept_quote") {
      await acceptQuote(b.shop,b.id,f,t,request.headers.get("User-Agent")||"");
      return data({success:"Quote and signature saved. If a provider signature is required, Atelier Elunora must countersign before checkout. Date availability is checked again before payment."},{headers:privateHeaders});
    }
    if (op === "invoice") {
      const d = details(b);
      if (!d.agreement?.acceptedAt)
        throw Error("Accept your booking agreement before payment.");
      if (d.customEvent && !contractReadyForPayment(currentContract(b, d)))
        throw Error("All required signatures must be saved before payment.");
      const { admin } = await unauthenticated.admin(b.shop);
      const url = await invoice(admin, b.shop, b.id, String(f.get("kind")));
      return data({ invoiceUrl: url }, { headers: privateHeaders });
    }
    if (op === "refresh") {
      const { admin } = await unauthenticated.admin(b.shop);
      const message = await refreshBookingPayments(admin,b.shop,b.id);
      return data(
        { success: message },
        { headers: privateHeaders },
      );
    }
    if (op === "complete_address") {
      await completeCustomerAddress(b.shop, b.id, f, t);
      return data({success: "Mailing address saved. Review your updated agreement before signing."}, {headers: privateHeaders});
    }
    if (op === "details") {
      await updateBooking(b.shop, b.id, "details", f, true);
      return data(
        { success: details(b).customEvent ? "Event details saved." : "Wedding details saved." },
        { headers: privateHeaders },
      );
    }
    if (op === "agreement") {
      const signed=await signBookingContract(b.shop,b.id,f,t,request.headers.get("User-Agent")||"");
      if (details(b).customEvent) return data({success:"Your signature is saved."}, {headers:privateHeaders});
      return data({success:signed.alreadySigned?"Your contract is already signed.":signed.contract.document.serviceAgreement?"Your signature is saved. Atelier Elunora will countersign before payment becomes available.":"Your signed contract is saved. You can now choose your payment option."},{headers:privateHeaders});
    }
    if (op === "message") {
      const text = String(f.get("text") || "").trim();
      if (!text || text.length > 4000)
        throw Error("Enter a message of up to 4,000 characters.");
      await db.bookingEvent.create({
        data: { shop: b.shop, bookingId: b.id, kind: "customer_message", text },
      });
      return data(
        { success: "Message saved for Atelier Elunora." },
        { headers: privateHeaders },
      );
    }
    throw Error("Unknown action.");
  } catch (error) {
    return data(
      {
        error:
          error instanceof Error
            ? error.message
            : "Unable to complete this action.",
      },
      { status: 400, headers: privateHeaders },
    );
  }
}
export default function Portal() {
  const portalRef = useRef<HTMLElement>(null);
  useEffect(() => {
    if (window.parent === window || new URLSearchParams(window.location.search).get("embed") !== "gallery") return;
    const portal = portalRef.current;
    if (!portal) return;
    portal.dataset.galleryEmbedded = "true";
    let frame = 0, previousHeight = 0;
    const report = () => {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() => {
        const height = Math.ceil(portal.getBoundingClientRect().height + portal.offsetTop);
        if (height === previousHeight || height < 1) return;
        previousHeight = height;
        window.parent.postMessage({type: "elunora-booking-height", height}, "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net");
      });
    };
    const observer = new ResizeObserver(report);
    observer.observe(portal);
    window.addEventListener("resize", report);
    report();
    return () => { observer.disconnect(); window.removeEventListener("resize", report); cancelAnimationFrame(frame); };
  }, []);
  const {
      booking: b,
      terms,
      events,
      payments,
      token,
    } = useLoaderData<typeof loader>(),
    result = useActionData<typeof action>(), navigation=useNavigation();
  const d = JSON.parse(b.detailsJson);
  const money = (n: number) =>
      new Intl.NumberFormat("en", {
        style: "currency",
        currency: terms.currency,
      }).format(n / 100),
    remaining = Math.max(0, b.totalCents - b.paidCents);
  const awaitingProvider=!!terms.contract?.document.serviceAgreement && !!terms.contract.signature && !contractReadyForPayment(terms.contract);
  const custom = terms.customEvent;
  const rate = custom?.includedTaxBps;
  const includedTax = rate ? includedTaxCents(b.totalCents, rate) : 0;
  const needsAddress = !!custom && b.status === "hold" && !terms.contract?.signature &&
    !!terms.contract?.document.serviceAgreement && !terms.agreement?.fields?.mailingAddress;
  const readyToPay = remaining > 0 &&
    ((!custom && !terms.agreement?.signatureRequired) || contractReadyForPayment(terms.contract)) &&
    !["cancelled", "paid_review", "waitlist", "quote_review", "quote_offered"].includes(b.status);
  const waitingForSignature = !!custom && awaitingProvider && b.status !== "cancelled";
  const hasRetainerChoice = !custom || terms.percent < 100;
  const checkout = useRef<HTMLAnchorElement>(null);
  useEffect(() => {
    if (custom && result && "invoiceUrl" in result) checkout.current?.focus();
  }, [custom, result]);
  const { revalidate, state } = useRevalidator();
  const canRefresh = navigation.state === "idle" && state === "idle";
  useEffect(() => {
    if (!waitingForSignature || !canRefresh) return;
    // Re-read this private portal when the customer comes back. This does not create an invoice.
    const checkSignature = () => { void revalidate(); };
    window.addEventListener("focus", checkSignature);
    return () => window.removeEventListener("focus", checkSignature);
  }, [waitingForSignature, canRefresh, revalidate]);
  const checkoutURL = custom && readyToPay && result && "invoiceUrl" in result ? result.invoiceUrl : null;
  const revised = !!custom && b.paidCents > 0 && !contractReadyForPayment(terms.contract);
  function paymentGuidance() {
    if (b.status === "paid_review") return "Your payment is being reviewed.";
    if (revised) return remaining > 0
      ? "Your previous payment is credited. Complete the revised agreement before paying the balance."
      : "Paid in full. Please complete the revised agreement. No additional payment is due.";
    if (!remaining) return "Paid in full — thank you.";
    if (checkoutURL) return "Your Shopify checkout is ready.";
    if (b.paidCents > 0) return b.balanceDueDate
      ? "Balance due " + (custom ? eventDate(b.balanceDueDate) : b.balanceDueDate)
      : "Your remaining balance is available below.";
    if (awaitingProvider) return "Payment becomes available after Atelier Elunora countersigns.";
    if (needsAddress) return "Add your mailing address below to complete your agreement.";
    if (terms.agreement?.signatureRequired && !contractReadyForPayment(terms.contract))
      return "Review and sign your agreement to continue.";
    if (!custom) return "Choose prepayment or pay in full below.";
    return hasRetainerChoice ? "Choose the retainer or pay in full below." : "Pay the full amount below.";
  }
  const paymentPanel = (
    <>
      <section id="event-payment" className="portal-card"><h2>At a glance</h2>
      {rate && <div className="payment-summary" style={{ marginBottom: 16 }}>
        <div><span>Service before tax</span><strong>{money(b.totalCents - includedTax)}</strong></div>
        <div><span>Sales tax ({taxRateLabel(rate)})</span><strong>{money(includedTax)}</strong></div>
        <div><span>Total including tax</span><strong>{money(b.totalCents)}</strong></div>
      </div>}
      <div className="payment-summary">
        {!rate && <div><span>Experience total</span><strong>{money(b.totalCents)}</strong></div>}
        <div><span>Paid toward booking</span><strong>{money(b.paidCents)}</strong></div>
        <div><span>{["quote_review","quote_offered","waitlist"].includes(b.status)?"Proposed balance":"Remaining balance"}</span><strong>{money(remaining)}</strong></div>
      </div>
      {custom && hasRetainerChoice && b.status === "hold" && !b.paidCents && <p>
        <strong>{terms.percent}% retainer · {money(percentAmount(b.totalCents, terms.percent))}</strong><br />
        {money(b.totalCents - percentAmount(b.totalCents, terms.percent))} after the retainer{b.balanceDueDate && ", due " + eventDate(b.balanceDueDate)}.
      </p>}
      {!["quote_review","quote_offered","waitlist","cancelled"].includes(b.status) &&
        <p className="muted">{paymentGuidance()}</p>}
      </section>
      {checkoutURL ? (
        <p role="status">
          <a ref={checkout} href={checkoutURL} target="_top" rel="noreferrer">
            Continue to secure Shopify checkout
          </a>
        </p>
      ) : readyToPay && (
        <Form method="post">
          <input type="hidden" name="op" value="invoice" />
          {!b.paidCents && hasRetainerChoice && (
            <button name="kind" value="prepayment" disabled={!!custom && navigation.state !== "idle"}>
              Pay {terms.percent}% {custom ? "retainer" : "prepayment"} ·{" "}
              {money(percentAmount(b.totalCents, terms.percent)+terms.keepsakesDue)}
            </button>
          )}{" "}
          <button name="kind" value={b.paidCents ? "balance" : "full"} disabled={!!custom && navigation.state !== "idle"}>
            {b.paidCents ? "Pay remaining balance" : "Pay in full"} ·{" "}
            {money(remaining+terms.keepsakesDue)}
          </button>
        </Form>
      )}
      {terms.keepsakesDue > 0 && <p className="muted">Payment buttons include {money(terms.keepsakesDue)} for your keepsakes, paid in full. Shopify adds shipping and any tax. Your wedding prepayment is {money(percentAmount(b.totalCents,terms.percent))}.</p>}
      {(!custom || readyToPay || b.status === "paid_review" || b.status === "confirmed") && (
        <Form method="post">
          <button name="op" value="refresh">
            Refresh Shopify payment status
          </button>
        </Form>
      )}
      <p className="muted">Payments update after Shopify confirms receipt. {rate ? "Sales tax is included in the amounts shown." : "Any additional tax appears at checkout."}</p>
    </>
  );
  return (
    <main className="customer-portal" ref={portalRef} style={custom ? { overflowWrap: "anywhere" } : undefined}>
      <link rel="stylesheet" href="/portal.css"/><link rel="stylesheet" href="/contract.css"/>
      <img
        src="/elunora-logo.png"
        alt="Atelier Elunora"
        style={{ width: 180, maxWidth: "100%", marginBottom: 16 }}
      />
      <p className="eyebrow">{custom ? "YOUR PRIVATE EVENT BOOKING" : "YOUR PRIVATE WEDDING STUDIO"}</p>
      <h1>{custom ? custom.name : "Your wedding, beautifully planned."}</h1>
      <p>
        {b.customerName} · {custom ? eventDate(b.weddingDate) : b.weddingDate} · {b.venue}
      </p>
      {!custom && <p>{d.preferredStartTime && `Preferred service start: ${d.preferredStartTime}`}</p>}
      <p className="status-badge">{({confirmed:"Booking confirmed",quote_offered:"Your quote is ready",quote_review:"Quote in review",waitlist:"On the waitlist",hold:awaitingProvider?"Awaiting Atelier Elunora signature":terms.contract&&!terms.contract.signature?"Review your agreement":"Awaiting payment",cancelled:"Booking cancelled",paid_review:"Payment in review"} as Record<string,string>)[b.status] || "Booking in progress"}</p>
      {custom && <>
        {waitingForSignature && <div role="status">
          <p>Atelier Elunora will countersign next. Reopen this same private link {remaining ? "to pay" : "to see your signed copy"}, or check here for the updated agreement.</p>
          <button type="button" disabled={!canRefresh} onClick={() => void revalidate()}>
            {canRefresh ? "Check signature status" : "Checking…"}
          </button>
        </div>}
        {readyToPay && <p><a href="#event-payment">Go to payment options</a></p>}
        <CustomEventSummary event={custom} guests={d.finalGuests || d.guests} holdExpiresAt={terms.holdExpiresAt} />
      </>}
      {b.status === "waitlist" && <p>Your waitlist request has been saved. Your date is not reserved and payment is unavailable until Atelier Elunora invites you to book.</p>}
      {b.status==="quote_review" && <p>Your quote is being reviewed, including travel and event requirements. Your date is not held and payment is unavailable.</p>}
      {b.status==="quote_offered" && <section className="portal-card"><h2>{custom ? "Your event quote" : "Your wedding quote"}</h2><p>Experience {money(terms.quoteReview.baseCents)} · Travel {money(terms.quoteReview.travelCents)} · Total {money(b.totalCents)}</p><p style={{whiteSpace:"pre-wrap"}}>{terms.quoteReview.notes}</p><p>We’ll check availability when you accept. Your date is not yet reserved.</p><p>Review and sign your personalized contract below to accept this quote.</p></section>}
      {result && (!custom || !("invoiceUrl" in result)) && (
        <p role={"error" in result?"alert":"status"}>
          {"error" in result ? (
            result.error
          ) : "success" in result ? (
            result.success
          ) : (
            <a href={result.invoiceUrl} target="_top" rel="noreferrer">
              Continue to secure Shopify checkout
            </a>
          )}
        </p>
      )}
      {custom && paymentPanel}
      {needsAddress && terms.contract && <Form method="post" className="portal-card">
        <h2>Complete your agreement</h2>
        <input type="hidden" name="contractHash" value={terms.contract.hash} />
        <label>Mailing address, including city, state and ZIP
          <textarea name="contract_mailingAddress" autoComplete="street-address" maxLength={1000} required />
        </label>
        <button name="op" value="complete_address" disabled={navigation.state !== "idle"}>
          Save address and review agreement
        </button>
      </Form>}
      {terms.contract && !needsAddress && !["waitlist","quote_review"].includes(b.status) && <section id="booking-contract" aria-label="Your booking contract">
        <p className="contract-status">{terms.contract.signature?(awaitingProvider?custom?"Your signature is saved. Atelier Elunora will review and countersign.":"Your signature is saved. Atelier Elunora will review and countersign before payment becomes available.":"Your signed contract is saved."):terms.agreement?.acceptedAt && !terms.agreement?.signatureRequired?"Your earlier agreement acceptance is recorded. An electronic signature has not been recorded for this copy.":revised?"Review and sign your revised agreement.":"Review and sign your contract before payment."}</p>
        <ContractCopy contract={terms.contract}/>
        {!terms.contract.signature && ["hold","confirmed","paid_review","quote_offered"].includes(b.status) &&
          <ContractSigning key={terms.contract.hash} contract={terms.contract} quoteRevision={b.status==="quote_offered"?terms.quoteReview.revision:undefined} busy={navigation.state!=="idle"}/>}
      </section>}
      {terms.contractHistory.length>0 && <details className="portal-card contract-history"><summary>Earlier signed contracts ({terms.contractHistory.length})</summary>{terms.contractHistory.map((copy:BookingContract)=><details key={copy.hash}><summary>Signed revision {copy.revision} · {copy.document.weddingDate}</summary><ContractCopy contract={copy}/></details>)}</details>}
      {d.changeRequest?.status==="offered" && <section className="portal-card"><h2>A new date for your celebration</h2><p>We can offer <strong>{d.changeRequest.offeredDate}</strong>. Your current date, {b.weddingDate}, stays reserved until you accept.</p><Form method="post"><input type="hidden" name="requestId" value={d.changeRequest.id}/><button name="op" value="accept_date">Accept offered date</button></Form><p className="muted">Availability is checked when you accept. Contact us if this date doesn’t suit you.</p></section>}
      {!custom && paymentPanel}
      {!custom && <details className="portal-card"><summary>Your collection & extras</summary>

      <p>
        {terms.package?.name || "Custom booking"} ·{" "}
        {d.finalGuests || d.guests || "Guest count to be confirmed"}
      </p>
      {terms.addons?.map(
        (a: { id: string; name: string; qty: number; priceCents: number }) => (
          <p key={a.id}>
            {a.name} × {a.qty} · {money(a.priceCents * a.qty)}
          </p>
        ),
      )}
      </details>}
      {terms.keepsakes && <section className="portal-card"><h2>Your keepsake order</h2>{terms.keepsakes.items.map((i:KeepsakeItem)=><p key={i.variantId}>{i.name} · {i.variantName} · {money(keepsakeLineTotal(i))}{i.bulkPricing&&<small className="keepsake-bundle-saving">Save 15% · {money(i.bulkPricing.savingCents)} off {money(i.bulkPricing.subtotalCents)}</small>}{i.bundleDiscount&&<small style={{display:"block"}}>Save 15% · {money(i.bundleDiscount.savingCents)} off the regular {money(i.bundleDiscount.originalUnitCents)}</small>}{i.cardColor&&<small className="matching-card-summary">Card lettering color: {i.cardColor.toUpperCase()}</small>}{i.cardWording&&<small className="matching-card-summary">Matching card: {i.cardWording}</small>}</p>)}<p>Keepsake subtotal: {money(terms.keepsakes.subtotalCents)} · Paid in full with your first checkout. Shipping and any tax are shown in Shopify.</p><p>{Object.keys(terms.keepsakeReceipts).length ? "Verified keepsake payment, net of refunds: "+money(Object.values(terms.keepsakeReceipts).reduce((sum,r)=>sum+r.creditCents,0)) : "Awaiting verified payment."}</p></section>}
      <details className="portal-card"><summary>Payment history</summary>
      {payments.map((p) => (
        <p key={p.id}>
          {p.kind} · Shopify receipt (including any keepsakes, shipping & tax): {money(p.receivedCents)} · Refunded{" "}
          {money(p.refundedCents)}
        </p>
      ))}
      </details>
      {!terms.contract && <details className="portal-card"><summary>Saved booking agreement</summary><p style={{whiteSpace:"pre-wrap"}}>{terms.agreement?.text || "Your contract is being prepared."}</p>{terms.agreement?.acceptedAt && <p>Earlier acceptance recorded {terms.agreement.acceptedAt}. No electronic signature is recorded.</p>}</details>}
      <details className="portal-card"><summary>{custom ? "Your event details" : "Your wedding details"}</summary>
      <Form method="post">
        <input type="hidden" name="op" value="details" />
        {custom && <p>
          {b.venue} · {d.finalGuests || d.guests} {Number(d.finalGuests || d.guests) === 1 ? "guest" : "guests"}<br />
          {d.venueContact && <>Venue contact · {d.venueContact}<br /></>}
          Send a message below to request a venue, contact or guest count change. We’ll review it with you before adjusting the price.
        </p>}
        {[
          "venue",
          "venueContact",
          "setupTime",
          "finalGuests",
          "artworkNotes",
          "accessNotes",
        ].filter(k => !custom || !["venue", "venueContact", "finalGuests"].includes(k)).map((k) => (
          <label key={k} style={{ display: "block", margin: 12 }}>
            {({venue:"Venue",venueContact:"Venue contact",setupTime:"Setup time",finalGuests:"Final guest count",artworkNotes:"Artwork notes",accessNotes:"Venue access notes"} as Record<string,string>)[k]}{" "}
            <input
              name={k}
              defaultValue={k === "venue" ? b.venue : d[k] || ""}
            />
          </label>
        ))}
        <button>{custom ? "Save event details" : "Save wedding details"}</button>
      </Form>
      <a
        href={"/calendar/" + b.id + "?token=" + token}
      >
        {custom ? "Download event calendar entry" : "Download wedding calendar entry"}
      </a>
      </details><details className="portal-card"><summary>Change your booking</summary>
      <p>Requests require our approval and are available until {terms.changePolicy.cutoffDays} days before your event when enabled. Refunds follow your saved policy.</p>
      {d.changeRequest && <p>Latest request: {d.changeRequest.kind} {d.changeRequest.date} · {d.changeRequest.status}</p>}
      {b.status==="confirmed" && terms.changePolicy.enabled && !["pending","offered"].includes(d.changeRequest?.status) && <Form method="post"><input type="hidden" name="op" value="change"/><label>Request type <select name="changeKind"><option value="reschedule">Reschedule</option><option value="cancel">Cancel booking</option></select></label><label>New date · reschedule only <input type="date" name="date"/></label><label>Reason<textarea name="reason" maxLength={4000} required/></label><button>Send request for owner review</button></Form>}
      </details><details className="portal-card"><summary>Contact Atelier Elunora</summary>
      <Form method="post">
        <input type="hidden" name="op" value="message" />
        <label>Your message<textarea name="text" maxLength={4000} required /></label>
        <button>Save message</button>
      </Form>
      </details><details className="portal-card"><summary>Booking activity</summary>
      {events.map((e) => (
        <p key={e.id}>{e.text}</p>
      ))}
      </details>
      {b.status==="confirmed" && (!custom || custom.type === "Wedding") && <WeddingKeepsakes shop={b.shop} confirmed/>}
      <footer>Thoughtfully created for your celebration.<br/>Atelier Elunora</footer>
    </main>
  );
}

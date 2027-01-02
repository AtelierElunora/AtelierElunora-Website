import { useRef, useState } from "react";
import { Form, Link } from "react-router";
import { amount, dueDate, percentAmount, type StudioConfig } from "./booking-rules";
import { includedTaxCents, parseIncludedTaxRate, taxRateLabel } from "./included-tax";
import { durationMinutes, eventTypes, holdOptions, serviceWindow } from "./custom-event";

type Props = {
  config: StudioConfig;
  settings: { prepaymentPercent: number; balanceDaysBefore: number; agreementText: string };
  today: string; fullAgreement: boolean; busy: boolean;
};

export function IncludedTaxNotice() {
  return <p>Use a verified sales tax rate. The booking total already includes this tax. Shopify will charge the agreed total without adding tax or reporting it as automatic sales tax. Record and report the included tax manually.</p>;
}

export function PaymentBreakdown({ total, currency, percent, paid = 0, includedTaxBps }: {
  total: string; currency: string; percent: number; paid?: number; includedTaxBps?: number;
}) {
  const money = (n: number) => new Intl.NumberFormat("en-US", { style: "currency", currency }).format(n / 100);
  let cents;
  try { cents = amount(total); } catch { return <p>Enter the agreed total to see the payment split.</p>; }
  if (cents < paid) return <p role="alert">This price is below the amount already paid.</p>;
  if (!cents) return <p>Enter a positive total.</p>;
  const credit = paid || percentAmount(cents, percent);
  const tax = includedTaxBps ? includedTaxCents(cents, includedTaxBps) : 0;
  return <div className="event-split" aria-live="polite">
    {includedTaxBps && <>
      <span>Service before tax <strong>{money(cents - tax)}</strong></span>
      <span>Sales tax ({taxRateLabel(includedTaxBps)}) <strong>{money(tax)}</strong></span>
      <span>Total including tax <strong>{money(cents)}</strong></span>
    </>}
    <span>{paid ? "Already paid" : percent + "% retainer"} <strong>{money(credit)}</strong></span>
    <span>Remaining balance <strong>{money(cents - credit)}</strong></span>
  </div>;
}

export function BookingStyles() {
  return <style>{`
    .event-form{background:#fffefa;border:1px solid #d6d2bc;border-radius:8px;padding:clamp(16px,3vw,28px);margin:22px 0;max-width:960px;line-height:1.5;color:#40432c}
    .event-form label small{display:block;margin-top:5px}
    .event-form summary{font:normal 24px Georgia,serif;cursor:pointer}
    .event-form h3{font:normal 22px Georgia,serif;border-top:1px solid #dddacb;padding-top:20px;margin:20px 0 14px}
    .event-form :is(input:not([type=checkbox]),select,textarea){appearance:auto;background:white;display:block;box-sizing:border-box;width:100%;min-width:0;min-height:44px;padding:10px;margin-top:5px;border:1px solid #b6b49f;border-radius:4px;color:#262921;font:inherit}
    .event-form label{display:block;min-width:0;margin-bottom:14px}
    .event-form button{font:inherit;cursor:pointer;color:white;background:#4a4b36;border:0;padding:12px 18px;border-radius:4px}
    .event-form button:disabled{opacity:.6;cursor:wait}
    .event-form input[type=checkbox]{accent-color:#4a4b36;width:18px;height:18px;vertical-align:middle}
    .event-form :focus-visible{outline:3px solid #a5804c;outline-offset:3px}
    .event-grid{display:grid;align-items:end;grid-template-columns:repeat(auto-fit,minmax(min(100%,200px),1fr));gap:0 18px}
    .event-split{display:flex;flex-wrap:wrap;gap:12px 32px;padding:15px;background:#eeeee6;margin:0 0 14px;border-radius:4px}
    .event-split strong{display:block;font:normal 25px Georgia,serif}
  `}</style>;
}

export function CelebrantFields({ names = [] }: { names?: string[] }) {
  return <fieldset style={{border:0, padding:0, margin:"0 0 18px", minWidth:0}}>
    <legend style={{padding:0, fontWeight:600}}>Who are we celebrating? (optional)</legend>
    <p style={{margin:"4px 0 10px"}}>Use one or both names. The booking client signs and pays.</p>
    <div className="event-grid">
      <label>First guest of honor<input name="celebrant1" defaultValue={names[0]} maxLength={120} /></label>
      <label>Second guest of honor<input name="celebrant2" defaultValue={names[1]} maxLength={120} /></label>
    </div>
  </fieldset>;
}

export function CustomBookingForm({ config, settings, today, fullAgreement, busy }: Props) {
  const [start, setStart] = useState(""), [end, setEnd] = useState("");
  const [total, setTotal] = useState(""), [date, setDate] = useState("");
  const [eventType, setEventType] = useState("");
  const [terms, setTerms] = useState(settings.agreementText);
  const [includeTax, setIncludeTax] = useState(false);
  const [rate, setRate] = useState("");
  const canIncludeTax = !fullAgreement && config.currency === "USD";
  const taxIncluded = canIncludeTax && includeTax;
  let includedTaxBps: number | undefined;
  let rateError = "";
  if (taxIncluded) {
    try { includedTaxBps = parseIncludedTaxRate(rate); }
    catch (err) { rateError = err instanceof Error ? err.message : "Enter the applicable sales tax rate."; }
  }
  const weddingWords = eventType && eventType !== "Wedding" &&
    /\b(?:weddings?|brides?|grooms?|bridal|newlyweds?|bridegrooms?)\b/i.test(terms);
  const standardDue = date.length === 10 && date >= today ? dueDate(date, settings.balanceDaysBefore) : "";
  const earliest = dueDate(today, -config.minimumNoticeDays);
  const duration = start && end && start !== end ? durationMinutes(start, end) : 0;
  return <details className="event-form">
    <BookingStyles />
    <summary>Create a custom booking</summary>
    <p>Prepare a private agreement with a negotiated price. The date hold starts when you create the link. You choose when to share it.</p>
    <Form method="post" autoComplete="off">
      <input type="hidden" name="op" value="create" />
      <input type="hidden" name="agreementMode" value={fullAgreement ? "full" : "short"} />
      <input type="hidden" name="agreementVersion" value={config.agreementVersion} />
      <input type="hidden" name="currency" value={config.currency} />
      <input type="hidden" name="percent" value={settings.prepaymentPercent} />
      <h3>Booking client</h3>
      <div className="event-grid">
        <label>Full name or business<input name="name" required maxLength={200} /></label>
        <label>Email<input name="email" type="email" required maxLength={254} /></label>
        <label>Phone{!fullAgreement && " (optional)"}<input name="phone" type="tel" required={fullAgreement} maxLength={40} /></label>
      </div>
      <div className="event-grid">
        <label>Mailing address (optional)<input name="contract_mailingAddress" maxLength={1000} />
          {fullAgreement && <small>If blank, the client must fill it in before signing.</small>}</label>
        <label>Entity signer and title (if any)<input name="contract_entitySigner" maxLength={1000} /></label>
      </div>
      <h3>Event</h3>
      <div className="event-grid">
        <label>Event type<select name="eventType" value={eventType} onChange={e=>setEventType(e.target.value)} required>
          <option value="" disabled>Choose a type</option>
          {eventTypes.map(type => <option key={type}>{type}</option>)}
        </select></label>
        <label>Event name<input name="eventName" maxLength={180} required /></label>
        <label>Expected guests<input name="guests" type="number" min={1} max={5000} required /></label>
      </div>
      <CelebrantFields />
      <label>Venue and address<input name="venue" maxLength={500} required /></label>
      <div className="event-grid">
        <label>Event date<input type="date" name="date" min={earliest} value={date} onChange={e=>setDate(e.target.value)} required /></label>
        <label>Service starts<input name="start" type="time" value={start} onChange={e=>setStart(e.target.value)} required /></label>
        <label>Service ends<input name="end" type="time" value={end} onChange={e=>setEnd(e.target.value)} required /></label>
      </div>
      {start && end && <p role="status">{duration ? serviceWindow({ start, end, durationMinutes: duration }) : "Choose different start and end times."}</p>}
      <label>Included services<textarea name="inclusions" rows={3} required maxLength={3000} placeholder="List the live service, extras, travel and any other inclusions." /></label>
      <label>Event-day contact (optional)<input name="contract_eventDayContact" maxLength={1000} /></label>
      <h3>Price and date hold</h3>
      {canIncludeTax && <label>
        <input name="includeSalesTax" type="checkbox" value="yes" checked={includeTax} onChange={e=>setIncludeTax(e.target.checked)} />
        {" "}Include sales tax in the agreed total
      </label>}
      {taxIncluded && <>
        <IncludedTaxNotice />
        <label>Included sales tax rate (%)
          <input name="includedTaxRate" inputMode="decimal" value={rate} onChange={e=>setRate(e.target.value)}
            required aria-invalid={!!rate && !!rateError} />
          {rate && rateError && <small role="alert">{rateError}</small>}
        </label>
      </>}
      <div className="event-grid">
        <label>{taxIncluded ? "Agreed total including tax" : "Agreed total before tax"} ({config.currency})<input name="total" inputMode="decimal" required value={total} onChange={e=>setTotal(e.target.value)} /></label>
        <label>Balance due<input key={date} type="date" name="balanceDueDate" min={today} max={date || undefined} defaultValue={standardDue >= today ? standardDue : ""} required /></label>
        <label>Hold the date for<select name="holdMinutes" defaultValue="1440">
          {holdOptions.map(([minutes, label]) => <option key={minutes} value={minutes}>{label}</option>)}
        </select></label>
      </div>
      {standardDue && standardDue < today && <p>The usual balance deadline has passed. Choose a deadline you and the client have agreed on.</p>}
      {!rateError && <PaymentBreakdown total={total} currency={config.currency}
        percent={settings.prepaymentPercent} includedTaxBps={includedTaxBps} />}
      <label>Guest count and pricing terms (optional)<textarea name="priceTerms" maxLength={2000} rows={3} placeholder="Include any final headcount deadline and prices for each guest range." />
        <small>These terms appear in the agreement. You can revise the amount manually once you have the final count.</small>
      </label>
      <h3>Agreement</h3>
      {fullAgreement
        ? <p>The client signs the full service agreement first. After you countersign, the same link opens checkout.</p>
        : <>
          <p>The client can pay after signing. Review the wording for package limits, wedding references, extra hours and deadlines that conflict with this quote.</p>
          {weddingWords && <p role="alert" style={{background:"#fff1d2", padding:12, borderLeft:"4px solid #98680d"}}>
            <strong>Check the wedding wording.</strong> You selected {eventType}. Review the agreement below and edit any terms that don’t apply to this event.
          </p>}
          <label>Agreement for this booking only<textarea name="terms" required maxLength={50000} rows={7}
            value={terms} onChange={e=>setTerms(e.target.value)} /></label>
        </>}
      <label>Additional agreed terms (optional)<textarea name="contract_specialTerms" rows={2} maxLength={1000} /></label>
      <label><input name="reviewed" type="checkbox" value="yes" required /> I reviewed the event details, pricing, deadline and agreement.</label>
      <button disabled={busy || !!rateError || (!!start && !!end && !duration)}>Create private booking link</button>
      <p><small>No invitation is sent automatically. The link lasts 30 days. After the date hold ends, availability is checked again.</small></p>
    </Form>
  </details>;
}

export function PrivateBookingLink({ url, id, expires }: {url: string; id: string; expires: string}) {
  const [status, setStatus] = useState("");
  const field = useRef<HTMLInputElement>(null);
  async function copy() {
    try { await navigator.clipboard.writeText(url); setStatus("Link copied."); }
    catch { field.current?.focus(); field.current?.select(); setStatus("Copy the selected link from the field above."); }
  }
  return <section className="event-form">
    <strong>Private agreement ready</strong>
    <p>Held until {new Date(expires).toLocaleString("en-US", {timeZone: "America/New_York", dateStyle: "medium", timeStyle: "short"})} ET. No invitation sent.</p>
    <label>Client link · valid for 30 days<input type="text" ref={field} readOnly value={url} onFocus={e=>e.target.select()} /></label>
    <div style={{display:"flex", alignItems:"center", gap:18, flexWrap:"wrap"}}>
      <button type="button" onClick={copy}>Copy private link</button>
      <a href={url} target="_blank" rel="noreferrer">Preview client view</a>
      <Link to={"/app/booking/" + id}>Manage booking</Link>
    </div>
    <p role="status">{status || "Save the link before leaving this page. A replacement will revoke the original."}</p>
  </section>;
}

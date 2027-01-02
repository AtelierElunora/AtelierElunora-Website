import { useState } from "react";
import { Form, useNavigation } from "react-router";
import { BookingStyles, CelebrantFields, IncludedTaxNotice, PaymentBreakdown } from "./CustomBookingForm";
import type { CustomEventDetails } from "./custom-event";

type Props = {
  booking: {totalCents: number; paidCents: number; status: string};
  details: {
    customEvent: CustomEventDetails; guests: number; finalGuests?: string;
    currency: string; prepaymentPercent: number; agreement: {contract: {hash: string}};
  };
};

export function CustomPriceRevision(props: Props) {
  if (!["hold", "confirmed"].includes(props.booking.status)) return null;
  return <RevisionForm key={props.details.agreement.contract.hash + props.booking.paidCents} {...props} />;
}

function RevisionForm({booking, details}: Props) {
  const [total, setTotal] = useState((booking.totalCents / 100).toFixed(2));
  const navigation = useNavigation();
  const { includedTaxBps } = details.customEvent;
  return <details className="event-form">
    <BookingStyles />
    <summary>Revise names, guest count or price</summary>
    <p>Review the agreed price for the final count. Changing the quote keeps prior payments and signed copies. The client must sign the revision before paying the remaining balance.</p>
    <Form method="post">
      <input type="hidden" name="op" value="revise_custom_price" />
      <input type="hidden" name="contractHash" value={details.agreement.contract.hash} />
      <input type="hidden" name="paidCents" value={booking.paidCents} />
      <CelebrantFields names={details.customEvent.celebrants} />
      <div className="event-grid">
        <label>Guest count<input name="guests" type="number" min={1} max={5000} required defaultValue={details.finalGuests || details.guests} /></label>
        <label>{includedTaxBps ? "Total including tax" : "Total before tax"} ({details.currency})<input name="total" inputMode="decimal" required value={total} onChange={e=>setTotal(e.target.value)} /></label>
      </div>
      {includedTaxBps && <IncludedTaxNotice />}
      <PaymentBreakdown total={total} paid={booking.paidCents} currency={details.currency}
        percent={details.prepaymentPercent} includedTaxBps={includedTaxBps} />
      <label>Guest count and pricing terms<textarea name="priceTerms" rows={4} maxLength={2000} defaultValue={details.customEvent.priceTerms} /></label>
      <label><input type="checkbox" name="reviewed" value="yes" required /> I reviewed the names, price, guest count and terms.</label>
      <button disabled={navigation.state !== "idle"}>Save revised agreement</button>
      <p><small>The same active client link shows the revision. No email or charge is sent.</small></p>
    </Form>
  </details>;
}

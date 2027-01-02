import { taxRateLabel } from "./included-tax";
import { moneyToCents } from "./payment-ledger.mjs";

type Payment = { id: string; bookingId: string; amountCents: number; currency: string };
type TaxSplit = { taxCents: number; rateBps: number };

function review(): never {
  throw Error("The tax-inclusive payment needs owner review. No additional tax or changes to the agreed total are allowed.");
}

// The final installment can absorb a rounding cent. Use the frozen split,
// never a new calculation from the current shop settings.
export function manualTaxSplit(d: any, p: Payment): TaxSplit | null {
  const rate = d.customEvent?.includedTaxBps;
  const split = d.manualTaxPayments?.[p.id];
  if (rate === undefined && split === undefined) return null;
  if (!split || !Number.isSafeInteger(rate) || rate <= 0 || rate > 9999 || rate !== split.rateBps ||
      !Number.isSafeInteger(split.taxCents) || split.taxCents <= 0 ||
      split.taxCents >= p.amountCents || d.keepsakePayments?.[p.id] || d.keepsakes ||
      d.source !== "owner" || p.currency !== "USD") review();
  return split;
}

const taxTitle = (split: TaxSplit) => "Sales tax included · " + taxRateLabel(split.rateBps);

export function manualTaxLines(p: Payment, split: TaxSplit, title: string) {
  const line = (label: string, key: string, cents: number) => ({
    title: label, quantity: 1, requiresShipping: false, taxable: false,
    customAttributes: [{ key, value: p.id }],
    originalUnitPriceWithCurrency: { amount: (cents / 100).toFixed(2), currencyCode: p.currency },
  });
  return [
    line(title, "_elunora_service_payment", p.amountCents - split.taxCents),
    line(taxTitle(split), "_elunora_tax_payment", split.taxCents),
  ];
}

function marked(item: any, key: string, value: string) {
  const attrs = item?.customAttributes;
  if (!Array.isArray(attrs)) return false;
  const matches = attrs.filter(a => a?.key === key);
  return matches.length === 1 && matches[0].value === value;
}

function verify(p: Payment, split: TaxSplit, order: any, paid: boolean) {
  const cents = (set: any) => moneyToCents(set?.presentmentMoney, p.currency);
  const lines = order?.lineItems?.nodes;
  if (!order?.id || !marked(order, "elunora_booking_id", p.bookingId) ||
      !marked(order, "elunora_payment_id", p.id) ||
      order.lineItems?.pageInfo?.hasNextPage !== false || !Array.isArray(lines) || lines.length !== 2 ||
      cents(order.totalPriceSet) !== p.amountCents || cents(order.totalTaxSet) !== 0 ||
      cents(order.totalShippingPriceSet) !== 0 || cents(order.totalDiscountsSet) !== 0) review();

  for (const line of lines) {
    if (line?.quantity !== 1 || line.requiresShipping !== false || line.taxable !== false ||
        line.variant !== null || line.customAttributes?.length !== 1 ||
        (paid ? !Array.isArray(line.discountAllocations) || line.discountAllocations.length !== 0
              : line.appliedDiscount !== null)) review();
  }
  const service = lines.find(line => marked(line, "_elunora_service_payment", p.id));
  const tax = lines.find(line => marked(line, "_elunora_tax_payment", p.id));
  if (!service || !tax || tax.title !== taxTitle(split) ||
      cents(service.originalUnitPriceSet) !== p.amountCents - split.taxCents ||
      cents(tax.originalUnitPriceSet) !== split.taxCents) review();
  return cents;
}

export function verifyManualTaxDraft(p: Payment, split: TaxSplit, draft: unknown) {
  verify(p, split, draft, false);
}

export function manualTaxCredit(p: Payment, split: TaxSplit, order: any) {
  const cents = verify(p, split, order, true);
  const received = cents(order.totalReceivedSet);
  const refunded = cents(order.totalRefundedSet);
  if (cents(order.currentTotalTaxSet) !== 0 || refunded > received ||
      (received !== 0 && received !== p.amountCents)) review();
  return {
    grandCents: p.amountCents, creditCents: received - refunded, netAdditionalTaxCents: 0,
    keepsakeCreditCents: 0, shippingCents: 0,
  };
}

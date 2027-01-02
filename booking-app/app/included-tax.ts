// A manually itemized quote is entered as a gross price, in cents.
// Keep integer amounts in both the signed document and the checkout snapshot.
export function parseIncludedTaxRate(text: string) {
  const match = /^(\d{1,2})(?:\.(\d{1,2}))?$/.exec(text.trim());
  const rateBps = match ? Number(match[1]) * 100 + Number((match[2] || "").padEnd(2, "0")) : 0;
  if (rateBps < 1 || rateBps > 9999)
    throw Error("Enter the sales tax percentage, such as 7.75.");
  return rateBps;
}

export function taxRateLabel(rateBps: number) {
  return (rateBps / 100).toFixed(2).replace(/\.?0+$/, "") + "%";
}

export function includedTaxCents(grossCents: number, rateBps: number) {
  if (!Number.isSafeInteger(grossCents) || grossCents < 0 ||
      !Number.isInteger(rateBps) || rateBps < 1 || rateBps > 9999)
    throw Error("Review the total and the included sales tax rate.");
  const divisor = BigInt(10000 + rateBps);
  const net = (BigInt(grossCents) * 10000n + divisor / 2n) / divisor;
  return grossCents - Number(net);
}

export function validateTaxSplit(total: number, first: number, rate: number, collected?: number) {
  const tax = includedTaxCents(total, rate);
  const firstTax = collected ?? includedTaxCents(first, rate);
  if (first < 1 || first > total || firstTax < 1 || firstTax >= first ||
      (total === first ? tax !== firstTax : tax <= firstTax || tax - firstTax >= total - first))
    throw Error("Check the included sales tax. Each payment needs a service amount and a sales tax line.");
}

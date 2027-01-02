import {GOOGLE_ADS_BOOKED_KIND} from "./google-ads";
import {googleAdsEventId} from "./google-ads-id.server";
import { matchingCardAttributes } from "./matching-card";
import { saveDateArtworkAttributes } from "./save-date-artwork.server";
import type { KeepsakeItem } from "./wedding-keepsakes";
import { validateWeddingKeepsakes } from "./wedding-keepsakes.server";
import { mixedCheckoutCredit, validateMixedLines } from "./mixed-checkout.mjs";
import { manualTaxSplit, manualTaxLines, verifyManualTaxDraft, manualTaxCredit } from "./manual-tax-payment.server";
import db from "./db.server";
import { checkoutCredit } from "./checkout-credit.mjs";
import { details, locked, reservePayment } from "./booking.server";
import { allocate, parseConfig, percentAmount } from "./booking-rules";
import { moneyToCents, reconcileOrder } from "./payment-ledger.mjs";
type Admin = {
  graphql: (
    query: string,
    options?: { variables: Record<string, unknown> },
  ) => Promise<Response>;
};
const draftFields = `
  id invoiceUrl customAttributes { key value } order { id }
  totalDiscountsSet { presentmentMoney { amount currencyCode } }
  totalShippingPriceSet { presentmentMoney { amount currencyCode } }
  totalTaxSet { presentmentMoney { amount currencyCode } }
  totalPriceSet { presentmentMoney { amount currencyCode } }
  lineItems(first:6) { pageInfo { hasNextPage } nodes {
    title taxable quantity requiresShipping variant { id }
    appliedDiscount { amountSet { presentmentMoney { amount currencyCode } } }
    customAttributes { key value } originalUnitPriceSet { presentmentMoney { amount currencyCode } }
  } }
`;
const create = `mutation ElunoraCreateInvoice($input: DraftOrderInput!) { draftOrderCreate(input:$input) {
  draftOrder { ${draftFields} } userErrors { field message }
} }`;
const recheck = `query ElunoraRecheckInvoice($id: ID!) { draftOrder(id:$id) { ${draftFields} } }`;
export const paymentSnapshotQuery = `query ElunoraVerifyPayment($id: ID!) { order(id:$id) {
  id updatedAt taxesIncluded customAttributes { key value }
  lineItems(first:6) { pageInfo { hasNextPage } nodes { id title taxable quantity requiresShipping variant { id } discountAllocations { allocatedAmountSet { presentmentMoney { amount currencyCode } } } customAttributes { key value } originalUnitPriceSet { presentmentMoney { amount currencyCode } } } }
  shippingLines(first:10) { pageInfo { hasNextPage } nodes { originalPriceSet { presentmentMoney { amount currencyCode } } } }
  refunds(first:20) { totalRefundedSet { presentmentMoney { amount currencyCode } }
    orderAdjustments(first:1) { pageInfo { hasNextPage } nodes { id } }
    refundLineItems(first:10) { pageInfo { hasNextPage } nodes { quantity lineItem { id } subtotalSet { presentmentMoney { amount currencyCode } } totalTaxSet { presentmentMoney { amount currencyCode } } } }
    refundShippingLines(first:10) { pageInfo { hasNextPage } nodes { subtotalAmountSet { presentmentMoney { amount currencyCode } } taxAmountSet { presentmentMoney { amount currencyCode } } } }
  }
  totalShippingPriceSet { presentmentMoney { amount currencyCode } }
  totalPriceSet { presentmentMoney { amount currencyCode } } totalTaxSet { presentmentMoney { amount currencyCode } }
  currentTotalTaxSet { presentmentMoney { amount currencyCode } } totalDiscountsSet { presentmentMoney { amount currencyCode } }
  totalReceivedSet { presentmentMoney { amount currencyCode } } totalRefundedSet { presentmentMoney { amount currencyCode } }
} }`;
const verify = paymentSnapshotQuery;
const draft = `query ElunoraDraftPayment($id: ID!) { draftOrder(id:$id) { id order { id } } }`;
export async function graphql(
  admin: Admin,
  q: string,
  variables: Record<string, unknown>,
) {
  const r = await admin.graphql(q, { variables });
  const body = await r.json();
  if (!r.ok || body.errors?.length)
    throw Error(
      "Shopify could not complete this request. Try refreshing the payment status.",
    );
  return body.data;
}
export async function invoice(
  admin: Admin,
  shop: string,
  id: string,
  kind: string,
) {
  const p = await reservePayment(shop, id, kind);
  const b = await db.weddingBooking.findFirstOrThrow({ where: { id, shop } });
  const bookingDetails=details(b);
  const plan=bookingDetails.keepsakePayments?.[p.id];
  const paymentLabel = kind === "prepayment" ? "reservation retainer" : kind === "balance" ? "remaining balance" : "full payment";
  let attempted=false;
  try {
    const split = manualTaxSplit(bookingDetails, p);
    if (split && (p.orderId || (p.status === "ready" && !p.invoiceUrl)))
      throw Error("Refresh your Shopify payment status before continuing.");
    if (p.invoiceUrl) {
      if (!split) return p.invoiceUrl;
      if (!p.draftOrderId) throw Error("Missing Shopify invoice. Contact the booking studio.");
      const { draftOrder } = await graphql(admin, recheck, { id: p.draftOrderId });
      verifyManualTaxDraft(p, split, draftOrder);
      if (draftOrder.id !== p.draftOrderId || draftOrder.order || !draftOrder.invoiceUrl)
        throw Error("Refresh your Shopify payment status before continuing.");
      return draftOrder.invoiceUrl as string;
    }
    const title = bookingDetails.customEvent
      ? `Atelier Elunora · ${bookingDetails.customEvent.type} · ${b.weddingDate} · ${paymentLabel}`
      : `Atelier Elunora ${kind} · wedding ${b.weddingDate}`;
    if(plan) await validateWeddingKeepsakes(shop,plan.items);
    attempted=true;
    const result = await graphql(admin, create, {
      input: {
        email: b.customerEmail,
        presentmentCurrencyCode: p.currency,
        acceptAutomaticDiscounts: false,
        allowDiscountCodesInCheckout: false,
        customAttributes: [
          { key: "elunora_booking_id", value: id },
          { key: "elunora_payment_id", value: p.id },
        ],
        tags: ["elunora-booking", `elunora-pay-${p.id}`, ...(split ? ["elunora-manual-sales-tax"] : [])],
        lineItems: split ? manualTaxLines(p, split, title) : [
          {
            title,
            quantity: 1,
            requiresShipping: false,
            taxable: bookingDetails.taxable !== false,
            ...(plan ? {customAttributes:[{key:"_elunora_service_payment",value:p.id}]} : {}),
            originalUnitPriceWithCurrency: {
              amount: (p.amountCents / 100).toFixed(2),
              currencyCode: p.currency,
            },
          },
          ...(plan ? plan.items.map((item: KeepsakeItem)=>({
            variantId:"gid://shopify/ProductVariant/"+item.variantId,
            quantity:item.quantity,
            ...((item.personalization || item.cardWording || item.cardColor) ? {customAttributes:[...(item.personalization ? saveDateArtworkAttributes(b,item.personalization) : []),...matchingCardAttributes(item.cardWording,item.cardColor)]} : {}),
            priceOverride:{amount:((item.bundleDiscount?.originalUnitCents ?? item.unitCents)/100).toFixed(2),currencyCode:p.currency},
            ...(item.bulkPricing ? {appliedDiscount:{title:"Booking bundle · Save 15%",description:"15% off the volume-priced magnet total",valueType:"PERCENTAGE",value:15}} : item.bundleDiscount?.savingCents ? {appliedDiscount:{title:"Booking bundle · Save 15%",description:"15% off keepsakes bundled with your wedding booking",valueType:"FIXED_AMOUNT",value:item.bundleDiscount.savingCents/100}} : {}),
          })) : []),
        ],
      },
    });
    if (result.draftOrderCreate.userErrors.length) {
      await db.bookingPayment.update({
        where: { id: p.id },
        data: { status: "failed" },
      });
      throw Error(
        "Shopify rejected the invoice: " + result.draftOrderCreate.userErrors.map((e: {message: string}) => String(e.message).replace(/[^\s<>]+@[^\s<>]+/g,"[email]").slice(0,200)).join("; "),
      );
    }
    const order = result.draftOrderCreate.draftOrder;
    // Persist identity even when Shopify returns an unexpected line snapshot.
    await db.bookingPayment.update({where:{id:p.id},data:{draftOrderId:order.id}});
    if (split) {
      verifyManualTaxDraft(p, split, order);
      if (order.order || !order.invoiceUrl) throw Error("The invoice needs owner review.");
    }
    if(plan) {
      const checked=validateMixedLines(plan,p.amountCents,p.currency,order.lineItems,p.id);
      if(moneyToCents(order.totalDiscountsSet?.presentmentMoney,p.currency)!==checked.discountCents)throw Error("Shopify changed the agreed prices. This invoice requires owner review.");
    }
    const grand = moneyToCents(
      order.totalPriceSet.presentmentMoney,
      p.currency,
    );
    const expectedSubtotal=p.amountCents+(plan?.subtotalCents||0);
    await db.bookingPayment.update({
      where: { id: p.id },
      data: {
        draftOrderId: order.id,
        expectedGrandTotalCents: grand,
        status: grand >= expectedSubtotal ? "ready" : "review",
        invoiceUrl: grand >= expectedSubtotal ? order.invoiceUrl : null,
      },
    });
    if (grand < expectedSubtotal)
      throw Error(
        "Shopify added tax or changed the quote. This invoice needs owner review before collection; no checkout link was released.",
      );
    return order.invoiceUrl as string;
  } catch (error) {
    await db.bookingPayment.updateMany({
      where: { id: p.id, status: "creating" },
      data: { status: attempted ? "review" : "failed" },
    });
    throw error;
  }
}
export async function refreshPayment(
  admin: Admin,
  shop: string,
  paymentId: string,
) {
  let p = await db.bookingPayment.findFirstOrThrow({
    where: { id: paymentId, shop },
  });
  if (!p.orderId && p.draftOrderId) {
    const data = await graphql(admin, draft, { id: p.draftOrderId });
    if (data.draftOrder?.order?.id)
      p = await db.bookingPayment.update({
        where: { id: p.id },
        data: { orderId: data.draftOrder.order.id },
      });
  }
  if (!p.orderId) return;
  const data = await graphql(admin, verify, { id: p.orderId });
  if (!data.order)
    throw Error(
      "Shopify order is unavailable. Historical orders may require owner review.",
    );
  return recordPayment(shop, p.id, data.order);
}
export async function refreshBookingPayments(admin: Admin, shop: string, bookingId: string) {
  const payments = await db.bookingPayment.findMany({where:{shop,bookingId}});
  let unavailable = 0;
  for (const payment of payments) {
    try { await refreshPayment(admin,shop,payment.id); }
    catch { unavailable++; }
  }
  return unavailable
    ? `Available payments refreshed. ${unavailable} payment record(s) need owner review; previously verified credit is retained.`
    : "Payments refreshed from Shopify.";
}
export async function recordPayment(
  shop: string,
  paymentId: string,
  order: unknown,
  eventId?: string,
  topic = "manual_refresh",
) {
  return locked(shop, async (tx) => {
    if (
      eventId &&
      (await tx.bookingWebhook.findUnique({ where: { id: eventId } }))
    )
      return;
    const p = await tx.bookingPayment.findFirstOrThrow({
        where: { id: paymentId, shop },
      }),
      b = await tx.weddingBooking.findFirstOrThrow({
        where: { id: p.bookingId, shop },
      }),
      d = details(b);
    const snapshot = order as { updatedAt: string };
    if (
      p.orderUpdatedAt &&
      Date.parse(snapshot.updatedAt) < p.orderUpdatedAt.getTime()
    )
      return;
    const plan=d.keepsakePayments?.[p.id];
    const split = manualTaxSplit(d, p);
    const allocation = split
      ? manualTaxCredit(p, split, order)
      : plan
        ? mixedCheckoutCredit(p.amountCents,p.currency,order,plan,p.id)
        : {...checkoutCredit(p.amountCents, p.currency, order),keepsakeCreditCents:0,shippingCents:0};
    const payments = await tx.bookingPayment.findMany({
      where: {
        shop,
        bookingId: b.id,
        orderId: { not: null },
        orderUpdatedAt: { not: null },
      },
    });
    const receipts = payments.map((x) => ({
      orderId: x.orderId,
      paymentId: x.id,
      kind: x.kind,
      receivedCents: x.receivedCents,
      refundedCents: x.refundedCents,
      updatedAt: x.orderUpdatedAt!.toISOString(),
      creditedCents:
        d.paymentCredits?.[x.id] ?? x.receivedCents - x.refundedCents,
    }));
    const result = reconcileOrder(
      {
        ...b,
        totalCents: b.totalCents - (d.openingPaidCents || 0),
        currency: d.currency,
        receipts,
      },
      {
        bookingId: b.id,
        shop,
        paymentId: p.id,
        orderId: p.orderId,
        kind: p.kind,
        expectedGrandTotalCents: allocation.grandCents,
        creditCents: allocation.creditCents,
      },
      order,
    );
    const receipt = result.receipts.find(
      (r: { paymentId: string }) => r.paymentId === p.id,
    );
    let status = b.status;
    if (
      result.paidCents > 0 &&
      receipt.receivedCents === allocation.grandCents &&
      b.status === "hold"
    ) {
      try {
        const s = await tx.bookingSettings.findUniqueOrThrow({
          where: { shop },
        });
        d.resources = allocate(
          parseConfig(s.configJson),
          s.dailyCapacity,
          await tx.weddingBooking.findMany({
            where: { shop, weddingDate: b.weddingDate },
          }),
          b.weddingDate,
          b.id,
        );
        status = "confirmed";
      } catch {
        status = "paid_review";
      }
    }
    if (result.overpaymentCents && status !== "cancelled")
      status = "paid_review";
    if (status === "cancelled")
      d.refundProposalCents = percentAmount(
        result.paidCents + (d.openingPaidCents || 0),
        d.cancellationRefundPercent,
      );
    d.paymentCredits = {
      ...d.paymentCredits,
      [p.id]: result.receipts.find(
        (r: { paymentId: string }) => r.paymentId === p.id,
      ).creditedCents,
    };
    d.paymentTaxes = {
      ...d.paymentTaxes,
      [p.id]: allocation.netAdditionalTaxCents,
    };
    if(plan) d.keepsakeReceipts={...d.keepsakeReceipts,[p.id]:{orderId:p.orderId,captured:receipt.receivedCents===allocation.grandCents,creditCents:allocation.keepsakeCreditCents,shippingCents:allocation.shippingCents,updatedAt:snapshot.updatedAt}};
    d.paymentStatus = result.paymentStatus;
    await tx.bookingPayment.update({
      where: { id: p.id },
      data: {
        expectedGrandTotalCents: allocation.grandCents,
        receivedCents: receipt.receivedCents,
        refundedCents: receipt.refundedCents,
        orderUpdatedAt: new Date(receipt.updatedAt),
        status:
          receipt.receivedCents === allocation.grandCents ? "settled" : "ready",
      },
    });
    await tx.weddingBooking.update({
      where: { id: b.id },
      data: {
        paidCents: result.paidCents + (d.openingPaidCents || 0),
        status,
        detailsJson: JSON.stringify(d),
      },
    });
    if(status==="confirmed" && result.paidCents>0){
      const leads=await tx.bookingLead.findMany({where:{shop,bookingId:b.id},orderBy:{createdAt:"asc"},take:1});
      if(leads[0]){const id=googleAdsEventId(shop,b.id,GOOGLE_ADS_BOOKED_KIND);await tx.bookingEvent.upsert({where:{id},create:{id,shop,bookingId:b.id,kind:GOOGLE_ADS_BOOKED_KIND,text:leads[0].id},update:{}});}
    }
    if (eventId)
      await tx.bookingWebhook.create({ data: { id: eventId, shop, topic } });
    if (result.paidCents + (d.openingPaidCents || 0) !== b.paidCents)
      await tx.bookingEvent.create({
        data: {
          shop,
          bookingId: b.id,
          kind: "payment",
          text: `Shopify verified payment: ${p.currency} ${(result.paidCents/100).toFixed(2)} applied to booking; ${p.currency} ${(result.remainingCents/100).toFixed(2)} remaining.`,
        },
      });
    return result;
  });
}
export async function enablePaymentWebhooks(admin: Admin) {
  const q = `mutation ElunoraPaymentWebhook($topic: WebhookSubscriptionTopic!, $webhookSubscription: WebhookSubscriptionInput!) { webhookSubscriptionCreate(topic:$topic,webhookSubscription:$webhookSubscription) { webhookSubscription { id topic uri } userErrors { field message } } }`;
  const existing = await graphql(
    admin,
    `
      query ElunoraExistingWebhooks {
        webhookSubscriptions(first: 250) {
          nodes {
            topic
            uri
          }
        }
      }
    `,
    {},
  );
  const targets = [
    ["ORDERS_PAID", "/webhooks/payments"],
    ["REFUNDS_CREATE", "/webhooks/payments"],
    ["ORDERS_CANCELLED", "/webhooks/payments"],
    ["APP_UNINSTALLED", "/webhooks/app/uninstalled"],
    ["APP_SCOPES_UPDATE", "/webhooks/app/scopes_update"],
  ];
  for (const [topic, path] of targets) {
    const uri = process.env.SHOPIFY_APP_URL + path;
    if (
      existing.webhookSubscriptions.nodes.some(
        (w: { topic: string; uri: string }) =>
          w.topic === topic && w.uri === uri,
      )
    )
      continue;
    const result = await graphql(admin, q, {
      topic,
      webhookSubscription: { uri },
    });
    if (result.webhookSubscriptionCreate.userErrors.length)
      throw Error(
        "Could not register payment notifications. Check the app permissions.",
      );
  }
}

export async function recoverInvoice(
  admin: Admin,
  shop: string,
  id: string,
  paymentId: string,
) {
  const p = await db.bookingPayment.findFirstOrThrow({
    where: { id: paymentId, bookingId: id, shop, status: "review" },
  });
  const result = await graphql(
    admin,
    `
      query ElunoraRecoverInvoice($query: String!) {
        draftOrders(first: 2, query: $query) {
          nodes { ${draftFields} }
        }
      }
    `,
    { query: "tag:elunora-pay-" + p.id },
  );
  if (result.draftOrders.nodes.length !== 1)
    throw Error(
      "Recovery requires exactly one matching Shopify invoice. Inspect Shopify draft orders before retrying.",
    );
  const draft = result.draftOrders.nodes[0],
    attrs = new Map(
      draft.customAttributes.map((a: { key: string; value: string }) => [
        a.key,
        a.value,
      ]),
    );
  if (
    attrs.get("elunora_booking_id") !== id ||
    attrs.get("elunora_payment_id") !== p.id
  )
    throw Error("Invoice linkage does not match.");
  const booking=await db.weddingBooking.findFirstOrThrow({where:{id,shop}});
  const d = details(booking);
  const split = manualTaxSplit(d, p);
  if (split) {
    verifyManualTaxDraft(p, split, draft);
    if ((p.draftOrderId && p.draftOrderId !== draft.id) || (!draft.order && !draft.invoiceUrl))
      throw Error("Recovered invoice needs owner review.");
  }
  const plan=d.keepsakePayments?.[p.id];
  if(plan){
    const checked=validateMixedLines(plan,p.amountCents,p.currency,draft.lineItems,p.id);
    if(moneyToCents(draft.totalDiscountsSet?.presentmentMoney,p.currency)!==checked.discountCents)throw Error("Recovered invoice prices require owner review.");
  }
  const expectedSubtotal=p.amountCents+(plan?.subtotalCents||0);
  const total = moneyToCents(draft.totalPriceSet.presentmentMoney, p.currency);
  await db.bookingPayment.update({
    where: { id: p.id },
    data: {
      draftOrderId: draft.id,
      orderId: draft.order?.id || null,
      expectedGrandTotalCents: total,
      invoiceUrl: total >= expectedSubtotal && !(split && draft.order) ? draft.invoiceUrl : null,
      status: total >= expectedSubtotal ? "ready" : "review",
    },
  });
  if (draft.order?.id) await refreshPayment(admin, shop, p.id);
  if (total < expectedSubtotal)
    throw Error(
      "Recovered invoice has a different tax-inclusive total. Void it and review the quote.",
    );
}

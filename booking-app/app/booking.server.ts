import { includedTaxCents, validateTaxSplit } from "./included-tax";
import { validateWeddingKeepsakes } from "./wedding-keepsakes.server";
import {eventAgreementSettings,validateAgreementSettings,readAgreementFields} from "./event-agreement";
import {currentContract,refreshContract,applyContractSignature,applyProviderSignature} from "./booking-contract.server";
import { cleanText, displayTime, readCelebrants, readCustomEvent, type CustomEventDetails } from "./custom-event";
import { readReferral } from "./referral-source";
import { validPortalLink } from "./portal-links";
import { randomBytes, createHash } from "node:crypto";
import db from "./db.server";
import { liveBookingShop } from "./live-store";
import {
  allocate,
  bookingToday,
  requireBookingNotice,
  amount,
  date,
  dueDate,
  parseConfig,
  percentAmount,
  quote,
} from "./booking-rules";
import type { Prisma } from "@prisma/client";
export const details = (b: { detailsJson: string }) =>
  JSON.parse(b.detailsJson);
export async function locked<T>(
  shop: string,
  fn: (tx: Prisma.TransactionClient) => Promise<T>,
) {
  return db.$transaction(
    async (tx) => {
      await tx.bookingSettings.upsert({
        where: { shop },
        create: { shop },
        update: {},
      });
      await tx.bookingSettings.update({
        where: { shop },
        data: { updatedAt: new Date() },
      });
      return fn(tx);
    },
    { timeout: 10000 },
  );
}
export function token() {
  return randomBytes(32).toString("hex");
}
export const hash = (t: string) => createHash("sha256").update(t).digest("hex");
export async function portalBooking(id: string, t: string) {
  if (!/^[a-f0-9]{64}$/.test(t))
    throw new Response("Link unavailable", { status: 404 });
  const b = await db.weddingBooking.findUnique({ where: { id } });
  const d = b && details(b);
  if (!d || !validPortalLink(d, hash(t)))
    throw new Response("Link unavailable", { status: 404 });
  return b!;
}
export function requireOrigin(request: Request) {
  const origin = request.headers.get("Origin");
  if (
    !origin ||
    origin !== new URL(process.env.SHOPIFY_APP_URL || request.url).origin
  )
    throw new Response("Invalid request origin", { status: 403 });
}
// Only the authenticated studio action calls this adapter. The public booking
// endpoint continues to calculate prices exclusively from the store catalog.
export async function createCustomBooking(shop: string, form: FormData) {
  const event = readCustomEvent(form);
  const full = form.get("agreementMode") === "full";
  if (form.get("reviewed") !== "yes") throw Error("Review the event details and agreement before creating a link.");
  return createBooking(shop, {
    source: "owner", accepted: false, contractRequested: true, addons: {},
    name: cleanText(form.get("name"), "the client name", 200, true),
    email: cleanText(form.get("email"), "the client email", 254, true),
    phone: cleanText(form.get("phone"), "the client phone number", 40, full),
    venue: cleanText(form.get("venue"), "the venue and address", 500, true),
    weddingDate: date(form.get("date")), guests: Number(form.get("guests")),
    totalCents: amount(form.get("total")), preferredStartTime: displayTime(event.start),
    agreementFields: {
      ...readAgreementFields(form, true), eventName: event.name,
      serviceEnd: displayTime(event.end) + (event.end < event.start ? " next day" : ""),
    },
    custom: {
      event, full, currency: String(form.get("currency")),
      version: Number(form.get("agreementVersion")),
      percent: Number(form.get("percent")),
      due: date(form.get("balanceDueDate")),
      terms: full ? "" : cleanText(form.get("terms"), "the booking agreement", 50000, true),
    },
  });
}

function checkoutHold(d: { customEvent?: CustomEventDetails; holdExpiresAt: string }) {
  const checkout = Date.now() + 15 * 60000;
  return new Date(d.customEvent && Date.parse(d.holdExpiresAt) > checkout
    ? Date.parse(d.holdExpiresAt) : checkout).toISOString();
}

export async function createBooking(
  shop: string,
  input: {
    name: string;
    email: string;
    venue: string;
    weddingDate: string;
    packageId?: string;
    guests: number;
    addons: Record<string, number>;
    totalCents?: number;
    keepsakes?: unknown;
    accepted: boolean;
    source: string;
    referralSource?: string;
    referralDetails?: string;
    contractRequested?: boolean;
    agreementFields?: Record<string,string>;
    phone?: string;
    preferredStartTime?: string;
    customerNotes?: string;
    paymentChoice?: string;
    waitlist?: boolean;
    quoteRequest?: boolean;
    custom?: {
      event: CustomEventDetails; full: boolean; currency: string;
      version: number; percent: number; due: string; terms: string;
    };
  },
) {
  if (
    !input.name.trim() ||
    input.name.length > 200 ||
    !/^\S+@\S+\.\S+$/.test(input.email) ||
    input.email.length > 254 ||
    input.venue.length > 500 ||
    !Number.isSafeInteger(input.guests) || input.guests < 1 || input.guests > 5000
  )
    throw Error("Enter customer name, email and venue.");
  if ((input.phone || "").length > 40 || (input.preferredStartTime || "").length > 100 || (input.customerNotes || "").length > 4000) throw Error("Booking details are too long.");
  const custom = input.custom;
  if (custom && (input.source !== "owner" || input.accepted || !input.contractRequested ||
      input.waitlist || input.quoteRequest || input.totalCents === undefined))
    throw Error("Only the booking studio can issue a custom agreement.");
  const referral = readReferral(input);
  const wedding = date(input.weddingDate);
  if (wedding < (custom ? bookingToday() : new Date().toISOString().slice(0, 10)))
    throw Error("Choose a future event date.");
  const keepsakes = await validateWeddingKeepsakes(shop, input.keepsakes, true);
  const rawToken = token();
  return locked(shop, async (tx) => {
    const s = await tx.bookingSettings.findUniqueOrThrow({ where: { shop } }),
      c = parseConfig(s.configJson);
    requireBookingNotice(c,wedding);
    const agreementProfile=eventAgreementSettings(JSON.parse(s.configJson).eventAgreement);
    if(agreementProfile.enabled)validateAgreementSettings(agreementProfile);
    const agreementFields=readAgreementFields(input.agreementFields||{}, !!custom);
    let balanceDaysBefore = s.balanceDaysBefore;
    if (custom) {
      if (custom.full !== agreementProfile.enabled || custom.currency !== c.currency ||
          custom.version !== c.agreementVersion || custom.percent !== s.prepaymentPercent)
        throw Error("Booking settings changed. Reload and review the terms before creating a link.");
      if (custom.due < bookingToday() || custom.due > wedding)
        throw Error("Choose a balance deadline from today through the event date.");
      if (custom.event.includedTaxBps != null) {
        if (agreementProfile.enabled || c.currency !== "USD" || keepsakes)
          throw Error("Manual sales tax requires a custom USD booking using the short agreement.");
        validateTaxSplit(input.totalCents!, percentAmount(input.totalCents!, s.prepaymentPercent), custom.event.includedTaxBps);
      }
      balanceDaysBefore = (Date.parse(wedding) - Date.parse(custom.due)) / 86400000;
      if (percentAmount(input.totalCents!, s.prepaymentPercent) < 1)
        throw Error("The retainer must be at least one cent.");
    }
    if(agreementProfile.enabled && input.source==="customer" && !agreementFields.mailingAddress)throw Error("Enter your mailing address for the agreement.");
    const q =
      input.totalCents !== undefined
        ? { totalCents: input.totalCents, package: null, addons: [] }
        : quote(c, input.packageId || "", input.guests, input.addons);
    if (
      !Number.isInteger(q.totalCents) ||
      q.totalCents < 1 ||
      q.totalCents > 2147483647
    )
      throw Error("Enter a positive booking total.");
    if (
      input.source === "customer" && !input.waitlist && !input.quoteRequest &&
      ((!s.agreementText.trim()&&!agreementProfile.enabled) || (!input.accepted && !input.contractRequested&&!agreementProfile.enabled))
    )
      throw Error("Accept the booking agreement to continue.");
    const bookings = await tx.weddingBooking.findMany({
      where: { shop, weddingDate: wedding },
    });
    const needsQuote = !input.waitlist && (input.quoteRequest || (input.source === "customer" && (c.travelApprovalRequired || (shop===liveBookingShop && (q.package?.maxGuests || 0)>200))));
    const resources = input.waitlist || needsQuote ? [] : allocate(c, s.dailyCapacity, bookings, wedding);
    const holdExpiresAt = new Date(Date.now() + (custom?.event.holdMinutes ?? 15) * 60000).toISOString();
    const b = await tx.weddingBooking.create({
      data: {
        shop,
        weddingDate: wedding,
        customerName: input.name.trim(),
        customerEmail: input.email.toLowerCase().trim(),
        venue: input.venue.trim(),
        status: input.waitlist ? "waitlist" : needsQuote ? "quote_review" : "hold",
        totalCents: q.totalCents,
        balanceDueDate: dueDate(wedding, balanceDaysBefore),
        detailsJson: JSON.stringify({
          ...(keepsakes ? { keepsakes } : {}),
          currency: c.currency,
          taxable: c.taxable,
          prepaymentPercent: s.prepaymentPercent,
          balanceDaysBefore,
          ...(custom ? { customEvent: custom.event } : {}),
          agreement: {
            text: agreementProfile.enabled?"Atelier Elunora full event service agreement":custom?.terms ?? s.agreementText,
            ...(custom && !agreementProfile.enabled ? {fields: agreementFields} : {}),
            ...(agreementProfile.enabled?{eventTemplate:agreementProfile,fields:agreementFields,preparedAt:new Date().toISOString()}:{}),
            version: c.agreementVersion,
            acceptedAt: input.accepted ? new Date().toISOString() : null,
          },
          cancellationRefundPercent: c.cancellationRefundPercent,
          changePolicy: {enabled:c.changesEnabled, cutoffDays:c.changeCutoffDays},
          quoteReview: needsQuote ? {status:"pending",baseCents:q.totalCents,travelCents:0,notes:""} : null,
          ...referral,
          phone: input.phone || "",
          preferredStartTime: input.preferredStartTime || "",
          customerNotes: input.customerNotes || "",
          paymentChoice: input.paymentChoice === "full" ? "full" : "prepayment",
          guests: input.guests,
          package: q.package,
          addons: q.addons,
          resources,
          holdExpiresAt,
          portalHash: hash(rawToken),
          portalExpiresAt: new Date(Date.now() + 30 * 86400000).toISOString(),
          checklist: {},
          source: input.source,
        }),
      },
    });
    const contractDetails=details(b);
    contractDetails.agreement.signatureRequired=input.contractRequested===true || agreementProfile.enabled;
    if(input.contractRequested || agreementProfile.enabled || input.waitlist || needsQuote) contractDetails.agreement.acceptedAt=null;
    const prepared = refreshContract(b,contractDetails);
    if (custom) {
      if (!prepared) throw Error("A custom booking requires an agreement.");
      const issues = prepared.document.serviceAgreement?.missingFields.filter(x => x !== "Customer mailing address");
      if (issues?.length) throw Error("Complete the agreement settings before booking. " + issues.join(", "));
    }
    const savedBooking=await tx.weddingBooking.update({where:{id:b.id},data:{detailsJson:JSON.stringify(contractDetails)}});
    await tx.bookingEvent.create({
      data: {
        shop,
        bookingId: b.id,
        kind: "created",
        text: input.waitlist ? "Waitlist request received; no date hold or payment." : needsQuote ? "Quote review requested; no date held or payment available." : custom ? "Custom event agreement prepared. Date held until " + holdExpiresAt + " pending payment." : "Booking created; date held for 15 minutes pending payment.",
      },
    });
    return { booking: savedBooking, portalToken: rawToken };
  });
}
// The last payment collects the unallocated cents of the signed tax, including
// after a price revision. Never infer the tax split of an ambiguous payment.
async function taxAlreadyCollected(tx: Prisma.TransactionClient, b: {id:string;shop:string;paidCents:number}, d: ReturnType<typeof details>) {
  const receipts = await tx.bookingPayment.findMany({where:{
    shop:b.shop, bookingId:b.id, status:"settled",
  }});
  let gross = 0, tax = 0;
  for (const p of receipts) {
    const part = d.manualTaxPayments?.[p.id];
    if (!part || part.rateBps !== d.customEvent.includedTaxBps || p.refundedCents ||
        p.receivedCents !== p.amountCents || !Number.isSafeInteger(part.taxCents) ||
        part.taxCents <= 0 || part.taxCents >= p.amountCents)
      throw Error("Review the sales tax and prior receipts before continuing.");
    tax += part.taxCents;
    gross += p.amountCents;
  }
  if (gross !== b.paidCents)
    throw Error("Review prior payments before collecting sales tax.");
  return tax;
}

export async function reservePayment(shop: string, id: string, kind: string) {
  return locked(shop, async (tx) => {
    const b = await tx.weddingBooking.findFirstOrThrow({ where: { id, shop } }),
      d = details(b);
    if (["cancelled", "paid_review", "waitlist", "quote_review", "quote_offered"].includes(b.status))
      throw Error("This booking requires owner review.");
    if(d.agreement?.signatureRequired){
      const contract=currentContract(b,d);
      if(!contract?.signature || contract.signature.documentHash!==contract.hash) throw Error("Sign your current booking contract before payment.");
      if(contract.document.serviceAgreement?.requiresProviderSignature && (!contract.providerSignature || contract.providerSignature.documentHash!==contract.hash))throw Error("Atelier Elunora must countersign your current agreement before payment.");
    }
    if (b.status === "hold") {
      const s = await tx.bookingSettings.findUniqueOrThrow({ where: { shop } });
      if(!b.paidCents && !(Date.parse(d.holdExpiresAt)>Date.now()))requireBookingNotice(parseConfig(s.configJson),b.weddingDate);
      d.resources = allocate(
        parseConfig(s.configJson),
        s.dailyCapacity,
        await tx.weddingBooking.findMany({
          where: { shop, weddingDate: b.weddingDate },
        }),
        b.weddingDate,
        b.id,
      );
      d.holdExpiresAt = checkoutHold(d);
      await tx.weddingBooking.update({
        where: { id },
        data: { detailsJson: JSON.stringify(d) },
      });
    }
    const existing = await tx.bookingPayment.findFirst({
      where: {
        shop,
        bookingId: id,
        status: { in: ["creating", "ready", "review"] },
      },
    });
    if (existing) {
      if (existing.kind !== kind || existing.status !== "ready")
        throw Error("An invoice is already pending or requires review.");
      return existing;
    }
    const remaining = Math.max(0, b.totalCents - b.paidCents);
    const amountCents =
      kind === "prepayment"
        ? b.paidCents
          ? 0
          : percentAmount(b.totalCents, d.prepaymentPercent)
        : ["full", "balance"].includes(kind)
          ? remaining
          : 0;
    if (!amountCents) throw Error("No payment is due for this option.");
    const payment = await tx.bookingPayment.create({
      data: { shop, bookingId: id, kind, currency: d.currency, amountCents, expectedGrandTotalCents: amountCents },
    });
    if (d.customEvent?.includedTaxBps != null) {
      if (d.currency !== "USD" || d.keepsakes || d.source !== "owner")
        throw Error("Review the manual sales tax settings for this booking.");
      const rateBps = d.customEvent.includedTaxBps;
      const prior = await taxAlreadyCollected(tx,b,d);
      const taxCents = includedTaxCents(b.paidCents + amountCents, rateBps) - prior;
      if (taxCents < 1 || taxCents >= amountCents)
        throw Error("This payment needs a sales tax review.");
      d.manualTaxPayments = {...d.manualTaxPayments, [payment.id]: {taxCents, rateBps}};
      await tx.weddingBooking.update({where:{id},data:{detailsJson:JSON.stringify(d)}});
    }
    if (d.keepsakes?.items?.length) {
      if (d.currency !== "USD") throw Error("Keepsake checkout requires USD. Contact Atelier Elunora.");
      const previous = await tx.bookingPayment.findMany({where:{shop,bookingId:id,status:{notIn:["void","failed"]}}});
      const alreadyAttached = previous.some(x => d.keepsakePayments?.[x.id]);
      if (!alreadyAttached) {
        if (b.paidCents) throw Error("The keepsake purchase needs owner review before another wedding payment.");
        d.keepsakePayments = {...d.keepsakePayments,[payment.id]:d.keepsakes};
        await tx.weddingBooking.update({where:{id},data:{detailsJson:JSON.stringify(d)}});
      }
    }
    return payment;
  });
}
export async function updateBooking(
  shop: string,
  id: string,
  op: string,
  form: FormData,
  viaPortal = false,
) {
  if (viaPortal && !["details", "accept_date"].includes(op)) throw Error("Owner access required.");
  return locked(shop, async (tx) => {
    const b = await tx.weddingBooking.findFirstOrThrow({ where: { id, shop } }),
      d = details(b);
    let data: Prisma.WeddingBookingUpdateInput = {};
    let text = "";
    if (op === "correct_custom_phone") {
      const agreement = d.agreement;
      const stored = agreement?.contract;
      if (!d.customEvent || d.source !== "owner" || b.status !== "hold" || b.paidCents ||
          !stored || !agreement.signatureRequired || agreement.acceptedAt || stored.signature || stored.providerSignature)
        throw Error("The client phone can only be corrected on an unsigned, unpaid custom booking.");
      const current = currentContract(b,d);
      if (!current || current.signature || current.hash !== stored.hash || current.hash !== form.get("contractHash"))
        throw Error("The agreement changed. Refresh the page before correcting the phone number.");
      if (await tx.bookingPayment.count({where:{shop, bookingId:id, OR:[
        {status:{notIn:["void","failed"]}}, {receivedCents:{gt:0}},
      ]}})) throw Error("Review existing invoices before correcting the phone number.");
      const phone = cleanText(form.get("phone"), "the client phone number", 40, true);
      if (!/^\+?[\d ().-]+$/.test(phone) || !/^\d{7,15}$/.test(phone.replace(/\D/g,"")))
        throw Error("Check the phone number, including the area code.");
      if (d.phone === phone) throw Error("The booking already has this phone number.");
      d.phone = phone;
      text = "Booking client phone corrected on the unsigned agreement.";
    } else if (op === "revise_custom_price") {
      if (!d.customEvent || d.source !== "owner" || !["hold", "confirmed"].includes(b.status))
        throw Error("Only active custom bookings can be revised.");
      const previous = currentContract(b, d);
      if (!previous || previous.hash !== form.get("contractHash") || String(b.paidCents) !== form.get("paidCents"))
        throw Error("This booking changed. Refresh and check the current agreement and payments.");
      if (form.get("reviewed") !== "yes") throw Error("Confirm the revised price and guest count.");
      if (await tx.bookingPayment.count({where:{shop,bookingId:id,status:{in:["creating","ready","review"]}}}))
        throw Error("Void pending invoices before revising the price.");
      const guests = Number(form.get("guests")), totalCents = amount(form.get("total"));
      if (!Number.isSafeInteger(guests) || guests < 1 || guests > 5000)
        throw Error("Enter a guest count between 1 and 5,000.");
      if (totalCents < 1 || (!b.paidCents && !percentAmount(totalCents, d.prepaymentPercent)) || totalCents < b.paidCents)
        throw Error("Check the total. It must cover payments already received and allow a positive retainer.");
      if (d.customEvent.includedTaxBps != null) {
        const prior = await taxAlreadyCollected(tx, b, d);
        validateTaxSplit(totalCents, b.paidCents || percentAmount(totalCents, d.prepaymentPercent),
          d.customEvent.includedTaxBps, b.paidCents ? prior : undefined);
      }
      const priceTerms = cleanText(form.get("priceTerms"), "guest count and price terms", 2000);
      const previousNames: string[] = d.customEvent.celebrants ?? [];
      const names = form.has("celebrant1") || form.has("celebrant2") ? readCelebrants(form) : previousNames;
      const namesChanged = JSON.stringify(names) !== JSON.stringify(previousNames);
      if (!namesChanged && totalCents === b.totalCents && guests === previous.document.guests && priceTerms === d.customEvent.priceTerms)
        throw Error("Change the names, guest count, price or pricing terms to create a revision.");
      if (namesChanged) {
        if (names.length) d.customEvent.celebrants = names;
        else delete d.customEvent.celebrants;
      }
      d.customEvent.priceTerms = priceTerms;
      d.finalGuests = String(guests);
      d.adjustmentPaidCents = b.paidCents;
      if (b.paidCents) d.paymentStatus = totalCents === b.paidCents ? "paid_in_full" : "partially_paid";
      data = { totalCents };
      text = (namesChanged ? "Updated guests of honor. " : "") + "Owner revised " + previous.document.guests + " guests / " + (b.totalCents / 100).toFixed(2)
        + " to " + guests + " guests / " + (totalCents / 100).toFixed(2) + " " + d.currency
        + ". Prior payments credited. New signatures required before checkout.";
    } else if(op==="contract_details"){
      if(b.status==="cancelled")throw Error("Cancelled bookings cannot be amended.");
      if(!d.agreement?.eventTemplate)throw Error("This booking does not use the full event agreement.");
      const fields = readAgreementFields(form, true);
      if (d.customEvent) {
        fields.eventName = d.customEvent.name;
        fields.serviceEnd = d.agreement.fields.serviceEnd;
      }
      d.agreement.fields={...d.agreement.fields,...fields};
      if(form.get("useLatestTemplate")==="yes"){
        const settings=await tx.bookingSettings.findUniqueOrThrow({where:{shop}});
        const profile=eventAgreementSettings(JSON.parse(settings.configJson).eventAgreement);validateAgreementSettings({...profile,enabled:true});
        d.agreement.eventTemplate=profile;
      }
      text="Owner updated agreement details; changed signed content requires both signatures again.";
    } else if (op === "prepare_contract") {
      if(b.status==="cancelled" || d.agreement?.contract?.signature)throw Error("This contract is already signed or the booking is cancelled.");
      if(await tx.bookingPayment.count({where:{shop,bookingId:id,status:{in:["creating","ready","review"]}}}))throw Error("Void pending invoices before requiring a new signature.");
      const settings=await tx.bookingSettings.findUniqueOrThrow({where:{shop}});
      const saved=d.agreement||{}, agreementText=saved.text?.trim()?saved.text:settings.agreementText;
      if(!agreementText?.trim())throw Error("Add your booking agreement in settings before preparing a contract.");
      const previousAcceptance=saved.previousAcceptance || (saved.acceptedAt?{text:saved.text,version:saved.version,acceptedAt:saved.acceptedAt}:null);
      d.agreement={...saved,text:agreementText,version:saved.text?.trim()?saved.version:parseConfig(settings.configJson).agreementVersion,previousAcceptance,acceptedAt:null,signatureRequired:true};
      text="Owner prepared a personalized contract for customer signature; no signature or payment recorded.";
    } else if (op === "offer_quote") {
      if (!["quote_review", "quote_offered"].includes(b.status) || b.paidCents) throw Error("Only unpaid quote requests can be priced.");
      if (await tx.bookingPayment.count({where:{bookingId:id,shop,status:{in:["creating","ready","review"]}}})) throw Error("Void pending invoices before changing a quote.");
      const baseCents=amount(form.get("base")), travelCents=amount(form.get("travel")), total=baseCents+travelCents;
      if (total<1 || total>2147483647) throw Error("Enter a valid quote total.");
      const notes=String(form.get("quoteNotes") || "").trim();
      if (!notes || notes.length>4000) throw Error("Explain the quote and travel approval, up to 4,000 characters.");
      d.quoteReview={status:"offered",baseCents,travelCents,notes,offeredAt:new Date().toISOString(),revision:(d.quoteReview?.revision || 0)+1};
      d.agreement={...d.agreement,acceptedAt:null};
      data={status:"quote_offered",totalCents:total};
      text="Owner offered a quote including travel; customer acceptance and availability check required. No date held.";
    } else if (op === "offer_date") {
      const change=d.changeRequest;
      if (b.status!=="confirmed" || change?.kind!=="reschedule" || !["pending","offered"].includes(change.status) || change.id!==String(form.get("requestId"))) throw Error("This reschedule request changed. Refresh the booking.");
      const offeredDate=date(form.get("offeredDate"));
      if(offeredDate<=new Date().toISOString().slice(0,10) || offeredDate===b.weddingDate) throw Error("Choose a different future date.");
      const settings=await tx.bookingSettings.findUniqueOrThrow({where:{shop}});
      requireBookingNotice(parseConfig(settings.configJson),offeredDate);
      allocate(parseConfig(settings.configJson),settings.dailyCapacity,await tx.weddingBooking.findMany({where:{shop,weddingDate:offeredDate}}),offeredDate,id);
      d.changeRequest={...change,id:token().slice(0,32),status:"offered",offeredDate,offeredAt:new Date().toISOString()};
      text=`Owner offered ${offeredDate}. Original date remains reserved until customer acceptance; offered date is not reserved.`;
    } else if (op === "approve_change" || op === "decline_change" || op === "accept_date") {
      const change=d.changeRequest;
      if (!change || change.status!==(op==="accept_date"?"offered":"pending") || change.id!==String(form.get("requestId"))) throw Error("This change request is no longer pending. Refresh the booking.");
      if (op==="approve_change" || op==="accept_date") {
        if (b.status!=="confirmed") throw Error("Only confirmed bookings can be changed.");
        if (change.kind==="reschedule") {
          const wedding=date(op==="accept_date"?change.offeredDate:change.date);
          if (wedding<=new Date().toISOString().slice(0,10)) throw Error("Choose a future date.");
          const settings=await tx.bookingSettings.findUniqueOrThrow({where:{shop}});
          requireBookingNotice(parseConfig(settings.configJson),wedding);
          d.resources=allocate(parseConfig(settings.configJson),settings.dailyCapacity,await tx.weddingBooking.findMany({where:{shop,weddingDate:wedding}}),wedding,id);
          data={weddingDate:wedding,balanceDueDate:dueDate(wedding,d.balanceDaysBefore)};
        } else {
          if(await tx.bookingPayment.count({where:{shop,bookingId:id,status:{in:["creating","ready","review"]}}})) throw Error("Void outstanding invoices before approving cancellation.");
          data={status:"cancelled"};
          d.refundProposalCents=percentAmount(b.paidCents,d.cancellationRefundPercent);
        }
      }
      d.changeRequest={...change,status:op==="decline_change"?"declined":"approved",reviewedAt:new Date().toISOString()};
      text=op!=="decline_change" ? `Owner approved customer ${change.kind} request. No refund has been transferred.` : `Owner declined customer ${change.kind} request; existing booking retained.`;
    } else if (op === "invite") {
      if (b.status !== "waitlist") throw Error("Only a waitlist request can be invited.");
      if (b.weddingDate < new Date().toISOString().slice(0, 10)) throw Error("Choose a future date before inviting.");
      const s = await tx.bookingSettings.findUniqueOrThrow({where:{shop}});
      requireBookingNotice(parseConfig(s.configJson),b.weddingDate);
      d.resources = allocate(parseConfig(s.configJson),s.dailyCapacity,await tx.weddingBooking.findMany({where:{shop,weddingDate:b.weddingDate}}),b.weddingDate,b.id);
      d.holdExpiresAt = new Date(Date.now()+15*60000).toISOString();
      data.status = "hold";
      text = "Owner invited waitlist customer; date held for 15 minutes. No email sent.";
    } else if (op === "reschedule") {
      const wedding = date(form.get("date"));
      if (
        wedding < new Date().toISOString().slice(0, 10) ||
        ["cancelled", "quote_review", "quote_offered", "waitlist"].includes(b.status)
      )
        throw Error("Cannot reschedule to this date.");
      const s = await tx.bookingSettings.findUniqueOrThrow({ where: { shop } });
      if(wedding!==b.weddingDate)requireBookingNotice(parseConfig(s.configJson),wedding);
      d.resources = allocate(
        parseConfig(s.configJson),
        s.dailyCapacity,
        await tx.weddingBooking.findMany({
          where: { shop, weddingDate: wedding },
        }),
        wedding,
        id,
      );
      data = {
        weddingDate: wedding,
        balanceDueDate: dueDate(wedding, d.balanceDaysBefore),
      };
      if (
        b.status === "paid_review" &&
        b.paidCents > 0 &&
        b.paidCents <= b.totalCents
      )
        data.status = "confirmed";
      text =
        "Event rescheduled from " + b.weddingDate + " to " + wedding + ".";
    } else if (op === "cancel") {
      data = { status: "cancelled" };
      d.refundProposalCents = percentAmount(
        b.paidCents,
        d.cancellationRefundPercent,
      );
      text =
        "Booking cancelled. Refund proposal " +
        d.refundProposalCents +
        " cents; no funds have been transferred.";
    } else if (op === "details") {
      for (const k of [
        "venueContact",
        "setupTime",
        "artworkNotes",
        "accessNotes",
        "finalGuests",
      ]) {
        if (d.customEvent && (k === "finalGuests" || (viaPortal && k === "venueContact"))) continue;
        const value = String(form.get(k) || "");
        if (value.length > 4000) throw Error("Event details are too long.");
        if (k === "finalGuests" && value.trim()) {
          const count = Number(value);
          if (!Number.isSafeInteger(count) || count < 1 || count > (d.package?.maxGuests || 5000))
            throw Error("Final guest count exceeds your package limit. Contact Atelier Elunora for an updated quote.");
        }
        d[k] = value;
      }
      const venue=viaPortal && d.customEvent ? b.venue : String(form.get("venue") || b.venue).slice(0,500);
      if(d.quoteReview?.status==="accepted" && venue!==b.venue) throw Error("Contact Atelier Elunora to review travel before changing an approved venue.");
      data.venue=venue;
      text = "Event details updated.";
    } else if (op === "checklist") {
      const key = String(form.get("key"));
      if (!["venue", "artwork", "guests", "equipment"].includes(key))
        throw Error("Invalid checklist item.");
      d.checklist = { ...d.checklist, [key]: form.get("done") === "yes" };
      text = "Checklist updated: " + key;
    } else if (op === "note") {
      text = String(form.get("text") || "").trim();
      if (!text || text.length > 4000)
        throw Error("Enter a note of up to 4,000 characters.");
    } else throw Error("Unknown action.");
    const previousContract=d.agreement?.contract;
    const revisedContract=refreshContract({...b,...data} as typeof b,d);
    if(previousContract?.signature && revisedContract?.hash!==previousContract.hash &&
       await tx.bookingPayment.count({where:{shop,bookingId:id,status:{in:["creating","ready","review"]}}}))
      throw Error("Void pending invoices before changing signed contract details.");

    await tx.weddingBooking.update({
      where: { id },
      data: { ...data, detailsJson: JSON.stringify(d) },
    });
    await tx.bookingEvent.create({
      data: { shop, bookingId: id, kind: op, text },
    });
  });
}

export async function requestBookingChange(shop: string, id: string, form: FormData) {
  return locked(shop, async tx => {
    const b=await tx.weddingBooking.findFirstOrThrow({where:{shop,id}}), d=details(b);
    const policy=d.changePolicy || {enabled:false,cutoffDays:30};
    const today=new Date().toISOString().slice(0,10);
    if(b.status!=="confirmed" || !policy.enabled || today>dueDate(b.weddingDate,policy.cutoffDays)) throw Error("Online changes are unavailable under your saved policy. Contact Atelier Elunora.");
    if(["pending","offered"].includes(d.changeRequest?.status)) throw Error("A change request is already awaiting review.");
    const kind=String(form.get("changeKind")), reason=String(form.get("reason") || "").trim();
    if(!["reschedule","cancel"].includes(kind) || !reason || reason.length>4000) throw Error("Choose a change type and enter a reason of up to 4,000 characters.");
    let wedding="";
    if(kind==="reschedule") {
      wedding=date(form.get("date"));
      if(wedding<=today || wedding===b.weddingDate) throw Error("Choose a different future date.");
      const settings=await tx.bookingSettings.findUniqueOrThrow({where:{shop}});
      requireBookingNotice(parseConfig(settings.configJson),wedding);
      allocate(parseConfig(settings.configJson),settings.dailyCapacity,await tx.weddingBooking.findMany({where:{shop,weddingDate:wedding}}),wedding,id);
    }
    d.changeRequest={id:token().slice(0,32),kind,date:wedding,reason,status:"pending",requestedAt:new Date().toISOString()};
    await tx.weddingBooking.update({where:{id},data:{detailsJson:JSON.stringify(d)}});
    await tx.bookingEvent.create({data:{shop,bookingId:id,kind:"customer_change",text:`Customer requested ${kind}${wedding?" to "+wedding:""}: ${reason}. Existing date remains reserved pending owner review.`}});
  });
}

export async function acceptQuote(shop: string,id: string,form:FormData,portalToken?:string,userAgent="") {
  return locked(shop,async tx=>{
    const b=await tx.weddingBooking.findFirstOrThrow({where:{shop,id}}), d=details(b);
    if(b.status!=="quote_offered" || d.quoteReview?.status!=="offered" || Number(form.get("revision"))!==d.quoteReview.revision) throw Error("The quote changed or is unavailable. Refresh before accepting.");
    if(form.get("accepted")!=="yes" || !d.agreement?.text?.trim()) throw Error("Accept the saved quote and booking agreement.");
    if(b.weddingDate<=new Date().toISOString().slice(0,10)) throw Error("This date has passed. Ask for an updated quote.");
    const settings=await tx.bookingSettings.findUniqueOrThrow({where:{shop}});
    requireBookingNotice(parseConfig(settings.configJson),b.weddingDate);
    d.resources=allocate(parseConfig(settings.configJson),settings.dailyCapacity,await tx.weddingBooking.findMany({where:{shop,weddingDate:b.weddingDate}}),b.weddingDate,id);
    d.holdExpiresAt=new Date(Date.now()+15*60000).toISOString();
    if(d.agreement?.signatureRequired || form.has("contractHash")){
      if(!portalToken || !validPortalLink(d,hash(portalToken)))throw Error("Your private booking link is unavailable or expired.");
      applyContractSignature(b,d,form,userAgent);
    } else d.agreement={...d.agreement,acceptedAt:new Date().toISOString()};
    d.quoteReview={...d.quoteReview,status:"accepted",acceptedAt:new Date().toISOString()};
    await tx.weddingBooking.update({where:{id},data:{status:"hold",detailsJson:JSON.stringify(d)}});
    await tx.bookingEvent.create({data:{shop,bookingId:id,kind:"quote",text:"Customer accepted the owner quote and agreement; date held for 15 minutes pending payment."}});
  });
}

export async function completeCustomerAddress(shop: string, id: string, form: FormData, rawToken: string) {
  return locked(shop, async tx => {
    const b = await tx.weddingBooking.findFirstOrThrow({ where: { shop, id } });
    const d = details(b);
    if (!/^[a-f0-9]{64}$/.test(rawToken) || !validPortalLink(d, hash(rawToken)))
      throw Error("Your private booking link is unavailable or expired.");
    const contract = currentContract(b, d);
    if (!d.customEvent || b.status !== "hold" || b.paidCents || !contract?.document.serviceAgreement ||
        contract.signature || d.agreement.fields?.mailingAddress || form.get("contractHash") !== contract.hash)
      throw Error("This agreement changed. Refresh to review the latest copy.");
    const { mailingAddress } = readAgreementFields(form);
    if (!mailingAddress) throw Error("Enter your mailing address for the agreement.");
    d.agreement.fields = { ...d.agreement.fields, mailingAddress };
    refreshContract(b, d);
    await tx.weddingBooking.update({ where: { id }, data: { detailsJson: JSON.stringify(d) } });
    await tx.bookingEvent.create({ data: { shop, bookingId: id, kind: "agreement_address",
      text: "Client supplied a missing mailing address before signing." } });
  });
}

export async function signBookingContract(shop:string,id:string,form:FormData,portalToken:string,userAgent=""){
  return locked(shop,async tx=>{
    const b=await tx.weddingBooking.findFirstOrThrow({where:{shop,id}}),d=details(b);
    if(!/^[a-f0-9]{64}$/.test(portalToken)||!validPortalLink(d,hash(portalToken)))throw Error("Your private booking link is unavailable or expired.");
    if(!["hold","confirmed","paid_review"].includes(b.status))throw Error("Your booking needs owner review before this contract can be signed.");
    if (d.customEvent && b.status === "hold" && !(Date.parse(d.holdExpiresAt) > Date.now())) {
      // An expired invitation remains readable but cannot take a competing date.
      const settings = await tx.bookingSettings.findUniqueOrThrow({ where: { shop } });
      const config = parseConfig(settings.configJson);
      requireBookingNotice(config, b.weddingDate);
      allocate(config, settings.dailyCapacity, await tx.weddingBooking.findMany({
        where: { shop, weddingDate: b.weddingDate },
      }), b.weddingDate, b.id);
    }
    const result=applyContractSignature(b,d,form,userAgent);
    if(result.alreadySigned)return result;
    await tx.weddingBooking.update({where:{id},data:{detailsJson:JSON.stringify(d)}});
    await tx.bookingEvent.create({data:{shop,bookingId:id,kind:"agreement",text:"Customer electronically signed contract revision "+result.contract.revision+"; document SHA-256 "+result.contract.hash+"."}});
    return result;
  });
}

export async function countersignBookingContract(shop:string,id:string,form:FormData){
  return locked(shop,async tx=>{
    const b=await tx.weddingBooking.findFirstOrThrow({where:{shop,id}}),d=details(b);
    if(!["hold","confirmed","paid_review"].includes(b.status))throw Error("This booking needs review before countersigning.");
    if(b.weddingDate<new Date().toISOString().slice(0,10))throw Error("Review the event date before countersigning.");
    const result=applyProviderSignature(b,d,form);
    if(result.alreadySigned)return result;
    if(b.status==="hold"){
      const settings=await tx.bookingSettings.findUniqueOrThrow({where:{shop}});
      if(!b.paidCents && !(Date.parse(d.holdExpiresAt)>Date.now()))requireBookingNotice(parseConfig(settings.configJson),b.weddingDate);
      d.resources=allocate(parseConfig(settings.configJson),settings.dailyCapacity,await tx.weddingBooking.findMany({where:{shop,weddingDate:b.weddingDate}}),b.weddingDate,id);
      d.holdExpiresAt=checkoutHold(d);
    }
    await tx.weddingBooking.update({where:{id},data:{detailsJson:JSON.stringify(d)}});
    await tx.bookingEvent.create({data:{shop,bookingId:id,kind:"provider_signature",text:"Authorized provider "+result.contract.providerSignature!.name+" countersigned revision "+result.contract.revision+"; document SHA-256 "+result.contract.hash+". Availability checked; no payment recorded."}});
    return result;
  });
}

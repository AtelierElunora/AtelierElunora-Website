import test, { after } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { rm } from "node:fs/promises";
import { build } from "esbuild";

if (process.env.ELUNORA_DATABASE_BACKEND) throw Error("Use local SQLite for this suite.");
const outfile = "tests/.custom-booking-bundle.mjs";
await build({
  stdin: { contents: 'export * from "./tests/server-entry"; export * from "./app/booking-rules";', resolveDir:process.cwd() },
  bundle:true, format:"esm", platform:"node", packages:"external", outfile,
});
const { db, createCustomBooking, createBooking, details, portalBooking, bookingToday, dueDate,
  invoice, refreshPayment, signBookingContract, countersignBookingContract, completeCustomerAddress,
  updateBooking, reservePayment, scheduleMail } = await import("./.custom-booking-bundle.mjs");
const shop = "events-" + randomUUID() + ".myshopify.com";
const day = n => dueDate(bookingToday(), -n);
const form = fields => {
  const f = new FormData();
  for (const [key, value] of Object.entries(fields)) f.set(key, value);
  return f;
};
const input = overrides => form({
  eventType:"Birthday", eventName:"Sample celebration", guests:190, date:day(60),
  name:"Test Client", email:"client@example.invalid", phone:"555-0100", venue:"Example venue",
  start:"17:00", end:"22:00", inclusions:"Live magnets, additional hour and travel included.",
  priceTerms:"Review the total when the final guest count arrives.", holdMinutes:1440,
  total:"1745.00", balanceDueDate:day(53), reviewed:"yes", currency:"USD", percent:30,
  agreementMode:"short", agreementVersion:1, terms:"Sample event-specific policy.", ...overrides,
});
const saved = id => db.weddingBooking.findFirstOrThrow({where:{shop,id}});
const contract = b => details(b).agreement.contract;
const signature = b => form({contractHash:contract(b).hash, signatureName:"Test Client", signatureConsent:"yes"});
const revision = (b, fields={}) => form({
  contractHash:contract(b).hash, paidCents:b.paidCents, reviewed:"yes", guests:140, total:"1495",
  priceTerms:"Final guest count confirmed.", ...fields,
});
const edit = (b, fields) => updateBooking(shop, b.id, "revise_custom_price", revision(b, fields));
const profile = {
  enabled:true, providerLegalName:"Example Studio LLC", providerAddress:"Example Lane",
  providerEmail:"studio@example.invalid", providerPhone:"555-0100", backupDeletionPeriod:"No backups kept.",
};
await db.bookingSettings.create({data:{shop, dailyCapacity:1, agreementText:"Standard terms"}});
after(async()=>{
  for (const table of ["bookingMail", "bookingEvent", "bookingPayment", "weddingBooking", "bookingSettings"])
    await db[table].deleteMany({where:{shop}});
  await db.$disconnect();
  await rm(outfile,{force:true});
});

test("studio validates financial terms, date window and confirmed review before reserving",async()=>{
  for (const fields of [{holdMinutes:0},{holdMinutes:1441},{eventType:"unexpected"},{date:day(5)},
    {end:"17:00"},{start:"24:00"},{total:"0"},{total:"12.345"},{venue:" "},{guests:0},{terms:" "},
    {inclusions:""},{balanceDueDate:day(-1)},{balanceDueDate:day(61)},{agreementVersion:2},
    {currency:"EUR"},{percent:10},{agreementMode:"full"},{reviewed:""}])
    await assert.rejects(createCustomBooking(shop,input(fields)));
  await assert.rejects(createBooking(shop,{name:"Test",email:"test@example.invalid",venue:"Hall",
    guests:20,source:"customer",custom:{},accepted:true}),/Only the booking studio/);
  assert.equal(await db.weddingBooking.count({where:{shop}}),0);
});

test("private custom link through signature, mock Shopify checkout, repricing and balance", async()=>{
  const {booking:b, portalToken:t} = await createCustomBooking(shop,input());
  const d=details(b);
  assert.equal(b.status,"hold");
  assert.equal(d.customEvent.durationMinutes,300);
  assert.equal(d.balanceDaysBefore,7);
  assert.equal(d.agreement.text,"Sample event-specific policy.");
  assert.equal((await db.bookingSettings.findUniqueOrThrow({where:{shop}})).agreementText,"Standard terms");
  assert.ok(Date.parse(d.holdExpiresAt)>Date.now()+23*3600000);
  assert.equal(contract(b).document.prepaymentCents,52350);
  assert.equal(contract(b).document.balanceCents,122150);
  assert.ok(!b.detailsJson.includes(t));
  await scheduleMail(shop);
  assert.equal(await db.bookingMail.count({where:{shop}}),0);
  await assert.rejects(createCustomBooking(shop,input()),/fully booked/);
  await assert.rejects(reservePayment(shop,b.id,"prepayment"),/Sign/);
  await assert.rejects(signBookingContract(shop,b.id,signature(b),"0".repeat(64)),/unavailable/);
  await assert.rejects(updateBooking(shop,b.id,"revise_custom_price",revision(b),true),/Owner/);
  await updateBooking(shop,b.id,"details",form({venue:"Different",venueContact:"Other",finalGuests:1,setupTime:"4 PM"}),true);
  const protectedCopy=await portalBooking(b.id,t);
  assert.equal(protectedCopy.venue,b.venue);
  assert.equal(details(protectedCopy).setupTime,"4 PM");
  assert.equal(contract(protectedCopy).hash,contract(b).hash);
  await signBookingContract(shop,b.id,signature(b),t);
  const price = {presentmentMoney:{amount:"523.50",currencyCode:"USD"}};
  const zero = {presentmentMoney:{amount:"0.00",currencyCode:"USD"}};
  let line;
  const admin={graphql:async (q,{variables})=>{
    assert.match(q,/draftOrderCreate/);
    line=variables.input.lineItems[0];
    return Response.json({data:{draftOrderCreate:{draftOrder:{
      id:"gid://shopify/DraftOrder/100", invoiceUrl:"https://example.invalid/checkout", totalPriceSet:price,
    },userErrors:[]}}});
  }};
  assert.equal(await invoice(admin,shop,b.id,"prepayment"),"https://example.invalid/checkout");
  assert.match(line.title,/Birthday.*retainer/);
  assert.doesNotMatch(line.title,/wedding/i);
  assert.equal(line.originalUnitPriceWithCurrency.amount,"523.50");
  assert.equal(line.taxable,true);
  assert.equal(details(await saved(b.id)).holdExpiresAt,d.holdExpiresAt);
  await assert.rejects(edit(b),/pending invoices/);
  const payment = await db.bookingPayment.findFirstOrThrow({where:{shop,bookingId:b.id}});
  const order = {
    id:"gid://shopify/Order/100",updatedAt:new Date().toISOString(),taxesIncluded:false,
    customAttributes:[{key:"elunora_booking_id",value:b.id},{key:"elunora_payment_id",value:payment.id}],
    lineItems:{nodes:[{quantity:1,originalUnitPriceSet:price}]},totalPriceSet:price,totalTaxSet:zero,
    currentTotalTaxSet:zero,totalDiscountsSet:zero,totalReceivedSet:price,totalRefundedSet:zero,
  };
  await refreshPayment({ graphql:async q => Response.json({data:q.includes("draftOrder(id:")
    ? {draftOrder:{order:{id:order.id}}} : {order}}) },shop,payment.id);
  const paid = await saved(b.id);
  assert.equal(paid.status,"confirmed");
  assert.equal(paid.paidCents,52350);
  await assert.rejects(edit(b),/changed/);
  await assert.rejects(edit(paid,{total:"500"}),/cover payments/);
  await edit(paid);
  const amended = await portalBooking(b.id,t);
  assert.equal(amended.paidCents,52350);
  assert.equal(amended.totalCents,149500);
  assert.equal(contract(amended).document.balanceCents,97150);
  assert.equal(contract(amended).document.guests,140);
  assert.equal(details(amended).agreement.contractHistory[0].signature.name,"Test Client");
  assert.equal(contract(amended).signature,null);
  await assert.rejects(reservePayment(shop,b.id,"balance"),/Sign/);
  await assert.rejects(signBookingContract(shop,b.id,signature(b),t),/changed/);
  await signBookingContract(shop,b.id,signature(amended),t);
  assert.equal((await reservePayment(shop,b.id,"balance")).amountCents,97150);
});

test("guests of honor stay separate from the one booking client and signer",async()=>{
  const fields = {date:day(63),celebrant1:"  Alex  ",celebrant2:"Zoë"};
  await assert.rejects(createCustomBooking(shop,input({...fields,celebrant1:"a".repeat(121)})),/name/);
  const {booking:b,portalToken:t}=await createCustomBooking(shop,input(fields));
  assert.deepEqual(details(b).customEvent.celebrants, ["Alex","Zoë"]);
  assert.equal(contract(b).document.customerName,"Test Client");
  await signBookingContract(shop,b.id,signature(b),t);
  const terms = {guests:190,total:"1745",priceTerms:details(b).customEvent.priceTerms};
  await edit(b,{...terms,celebrant1:"Alex",celebrant2:"Jo"});
  const changed=await portalBooking(b.id,t);
  assert.equal(contract(changed).signature,null);
  assert.deepEqual(details(changed).customEvent.celebrants,["Alex","Jo"]);
  assert.equal(details(changed).agreement.contractHistory[0].signature.name,"Test Client");
  await edit(changed,{...terms,celebrant1:"Alex",celebrant2:""});
  assert.deepEqual(details(await saved(b.id)).customEvent.celebrants,["Alex"]);
});

test("an expired custom hold cannot take a competing date at signing or payment",async()=>{
  for (const offset of [61,62]) {
    const {booking:b,portalToken:t} = await createCustomBooking(shop,input({date:day(offset)}));
    if (offset===62) await signBookingContract(shop,b.id,signature(b),t);
    const d=details(await saved(b.id));
    d.holdExpiresAt = new Date(Date.now()-60000).toISOString();
    await db.weddingBooking.update({where:{id:b.id},data:{detailsJson:JSON.stringify(d)}});
    await createCustomBooking(shop,input({date:day(offset)}));
    if (offset===61) await assert.rejects(signBookingContract(shop,b.id,signature(b),t),/fully booked/);
    else await assert.rejects(reservePayment(shop,b.id,"prepayment"),/fully booked/);
    assert.equal(await db.bookingPayment.count({where:{bookingId:b.id}}),0);
  }
});

test("manual sales tax stays inside the agreed amount on full and split checkouts", async()=>{
  const values = {includeSalesTax:"yes", includedTaxRate:"7.75", holdMinutes:4320, date:day(82)};
  for (const rate of ["", "-7.75", "7.755", "0", "7e2", "100", "Infinity"])
    await assert.rejects(createCustomBooking(shop,input({...values,includedTaxRate:rate})), /tax/);
  await assert.rejects(createCustomBooking(shop,input({...values,includeSalesTax:"",includedTaxRate:"7.75"})), /tax/);
  const money=n=>({presentmentMoney:{amount:(n/100).toFixed(2),currencyCode:"USD"}});
  const zero=money(0);
  for(const [offset,plan] of [
    [82,[["prepayment",48585,3765],["balance",113364,8786]]],
    [83,[["full",161949,12551]]],
    [84,[["full",161949,12551]]],
  ]) {
    const {booking:b,portalToken:t}=await createCustomBooking(shop,input({...values,date:day(offset)}));
    const d=details(b);
    assert.equal(d.customEvent.includedTaxBps,775);
    assert.equal(d.agreement.contract.document.customEvent.includedTaxBps,775);
    assert.ok(Date.parse(d.holdExpiresAt)>Date.now()+71*3600000);
    await assert.rejects(reservePayment(shop,b.id,"full"),/Sign/);
    await signBookingContract(shop,b.id,signature(b),t);
    let paid=0;
    for (const [kind,net,tax] of plan) {
      let draft;
      const gross=net+tax;
      const admin={graphql:async(q,{variables:{input}})=>{
        assert.match(q,/draftOrderCreate/);
        assert.equal(input.lineItems.length,2);
        assert.deepEqual(input.lineItems.map(x=>x.originalUnitPriceWithCurrency.amount),
          [net,tax].map(n=>(n/100).toFixed(2)));
        for(const item of input.lineItems) {
          assert.equal(item.taxable,false);
          assert.equal(item.requiresShipping,false);
        }
        assert.match(input.lineItems[1].title,/7\.75%/);
        const nodes=input.lineItems.map(x=>({...x,variant:null,appliedDiscount:null,
          originalUnitPriceSet:{presentmentMoney:x.originalUnitPriceWithCurrency}}));
        draft={id:"gid://shopify/DraftOrder/"+randomUUID(),invoiceUrl:"https://example.invalid/preview",
          customAttributes:input.customAttributes,totalDiscountsSet:zero,totalTaxSet:zero,totalShippingPriceSet:zero,
          totalPriceSet:money(gross+(offset===84?1:0)), lineItems:{pageInfo:{hasNextPage:false},nodes}};
        return Response.json({data:{draftOrderCreate:{draftOrder:draft,userErrors:[]}}});
      }};
      if(offset===84) {
        await assert.rejects(invoice(admin,shop,b.id,kind));
        const review=await db.bookingPayment.findFirstOrThrow({where:{bookingId:b.id,kind}});
        assert.equal(review.status,"review");
        assert.equal(review.invoiceUrl,null);
        continue;
      }
      assert.equal(await invoice(admin,shop,b.id,kind),draft.invoiceUrl);
      const payment=await db.bookingPayment.findFirstOrThrow({where:{bookingId:b.id,kind}});
      assert.equal(payment.amountCents,gross);
      assert.equal(payment.expectedGrandTotalCents,gross);
      assert.equal(details(await saved(b.id)).manualTaxPayments[payment.id].taxCents,tax);
      const order={...draft,id:"gid://shopify/Order/"+randomUUID(),updatedAt:new Date().toISOString(),
        taxesIncluded:false,currentTotalTaxSet:zero,totalReceivedSet:money(gross),totalRefundedSet:zero,
        shippingLines:{nodes:[],pageInfo:{hasNextPage:false}}};
      for(const l of order.lineItems.nodes) l.discountAllocations=[];
      await refreshPayment({graphql:async q=>Response.json({data:q.includes("draftOrder(id:")
        ? {draftOrder:{order:{id:order.id}}}:{order}})},shop,payment.id);
      paid+=gross;
      const updated=await saved(b.id);
      assert.equal(updated.paidCents,paid);
      assert.equal(updated.status,"confirmed");
      assert.equal(details(updated).agreement.contract.hash,d.agreement.contract.hash);
    }
    assert.equal(paid,offset===84?0:174500);
  }
});

test("an owner can correct only the phone on an unsigned custom agreement without reissuing its link", async()=>{
  const {booking:b,portalToken:t}=await createCustomBooking(shop,input({
    phone:"",date:day(88),holdMinutes:4320,includeSalesTax:"yes",includedTaxRate:"7.75",
  }));
  const d=details(b);
  const correct=(row,phone,portal=false)=>updateBooking(shop,b.id,"correct_custom_phone",form({
    phone,contractHash:contract(row).hash,guests:"50",total:"32",holdMinutes:"15",terms:"Different",
  }),portal);
  const number="(202) 555-0186";
  await assert.rejects(correct(b,number,true),/Owner/);
  for (const bad of ["","123","other","000\n1111111","+1".repeat(21)])
    await assert.rejects(correct(b,bad),/phone/);
  const pending=await db.bookingPayment.create({data:{
    shop,bookingId:b.id,kind:"prepayment",currency:"USD",amountCents:52350,expectedGrandTotalCents:52350,
  }});
  await assert.rejects(correct(b,number),/invoices/);
  await db.bookingPayment.update({where:{id:pending.id},data:{status:"failed"}});
  await correct(b,number);
  const edited=await portalBooking(b.id,t);
  const post=details(edited);
  assert.equal(post.phone,number);
  assert.deepEqual(contract(edited).document,{...contract(b).document,phone:number});
  assert.equal(contract(edited).signature,null);
  assert.equal(contract(edited).revision,contract(b).revision+1);
  for(const key of ["holdExpiresAt","portalExpiresAt","portalHash","customEvent","prepaymentPercent","currency"])
    assert.deepEqual(post[key],d[key]);
  for(const key of ["paidCents","totalCents","balanceDueDate","weddingDate","status","customerEmail","customerName"])
    assert.equal(edited[key],b[key]);
  assert.equal(await db.bookingMail.count({where:{shop,bookingId:b.id}}),0);
  await assert.rejects(correct(b,"(202) 555-0173"),/changed/);
  await assert.rejects(signBookingContract(shop,b.id,signature(b),t),/changed/);
  await signBookingContract(shop,b.id,signature(edited),t);
  await assert.rejects(correct(edited,"(202) 555-0173"),/unsigned/);
  assert.equal(contract(await portalBooking(b.id,t)).document.phone,number);
});

test("full agreement allows only a missing address, freezes reviewed terms, requires owner countersignature",async()=>{
  await db.bookingSettings.update({where:{shop},data:{configJson:JSON.stringify({eventAgreement:profile})}});
  const fields = {date:day(22),balanceDueDate:day(15),agreementMode:"full",contract_specialTerms:"Agreed travel included."};
  await assert.rejects(createCustomBooking(shop,input({...fields,phone:""})),/phone/);
  const {booking:b,portalToken:t} = await createCustomBooking(shop,input(fields));
  assert.deepEqual(contract(b).document.serviceAgreement.missingFields,["Customer mailing address"]);
  await assert.rejects(signBookingContract(shop,b.id,signature(b),t),/mailing address/);
  const address = form({contractHash:contract(b).hash,contract_mailingAddress:"Example Lane",contract_specialTerms:"Ignore"});
  await assert.rejects(completeCustomerAddress(shop,b.id,address,"0".repeat(64)),/unavailable/);
  await completeCustomerAddress(shop,b.id,address,t);
  const ready = await saved(b.id);
  assert.equal(details(ready).agreement.fields.specialTerms,fields.contract_specialTerms);
  await assert.rejects(completeCustomerAddress(shop,b.id,address,t),/changed/);
  await assert.rejects(signBookingContract(shop,b.id,signature(b),t),/changed/);
  await signBookingContract(shop,b.id,signature(ready),t);
  await assert.rejects(reservePayment(shop,b.id,"prepayment"),/countersign/);
  await countersignBookingContract(shop,b.id,form({contractHash:contract(ready).hash,
    providerName:"Example Owner",providerTitle:"Owner",providerConsent:"yes"}));
  assert.equal(details(await portalBooking(b.id,t)).holdExpiresAt,details(b).holdExpiresAt);
  assert.equal((await reservePayment(shop,b.id,"prepayment")).amountCents,52350);
});

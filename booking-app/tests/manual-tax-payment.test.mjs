import { build } from "esbuild";
import { createRequire } from "node:module";
import test from "node:test";
import assert from "node:assert/strict";

const { outputFiles } = await build({
  stdin: { contents: `
    export { invoice, recoverInvoice } from "./app/payment.server";
    export * from "./app/manual-tax-payment.server";
  `, resolveDir:process.cwd() },
  bundle:true, platform:"node", format:"cjs", jsx:"automatic", packages:"external", write:false,
  external:["./db.server", "./booking.server", "./wedding-keepsakes.server", "./save-date-artwork.server"],
});
const require = createRequire(import.meta.url);
const mod = {exports:{}};
let p, details;
const db = {
  bookingPayment:{
    findFirstOrThrow: async()=>p,
    update: async({data})=>Object.assign(p,data),
    updateMany:async({where,data})=>{ if(p.status===where.status) Object.assign(p,data); },
  },
  weddingBooking:{findFirstOrThrow:async()=>({id:"booking",weddingDate:"2031-01-15"})},
};
const mocks={
  "./db.server":db, "./booking.server":{reservePayment:async()=>p,details:()=>details},
  "./wedding-keepsakes.server":{}, "./save-date-artwork.server":{},
};
new Function("require","module","exports",outputFiles[0].text)(name=>mocks[name]||require(name),mod,mod.exports);
const {invoice,recoverInvoice,manualTaxLines,manualTaxSplit,manualTaxCredit,verifyManualTaxDraft}=mod.exports;
const money=c=>({presentmentMoney:{amount:(c/100).toFixed(2),currencyCode:"USD"}});
function setup(amountCents=52350,taxCents=3765) {
  p={id:"payment",bookingId:"booking",status:"creating",amountCents,currency:"USD"};
  const rateBps=775;
  const split={rateBps,taxCents};
  details={source:"owner",customEvent:{type:"Birthday",includedTaxBps:rateBps},manualTaxPayments:{payment:split}};
  return split;
}
function draft(input) {
  return {
    id:"draft", order:null, invoiceUrl:"https://example.invalid/pay", customAttributes:input.customAttributes,
    totalTaxSet:money(0),totalShippingPriceSet:money(0),totalDiscountsSet:money(0),totalPriceSet:money(p.amountCents),
    lineItems:{pageInfo:{hasNextPage:false},nodes:input.lineItems.map(l=>({...l,variant:null,
      appliedDiscount:null,originalUnitPriceSet:{presentmentMoney:l.originalUnitPriceWithCurrency}}))},
  };
}
function paymentOrder(split) {
  const o=draft({customAttributes:[{key:"elunora_booking_id",value:"booking"},{key:"elunora_payment_id",value:"payment"}],
    lineItems:manualTaxLines(p,split,"Service")});
  for (const line of o.lineItems.nodes) line.discountAllocations=[];
  return {...o, totalReceivedSet:money(p.amountCents),totalRefundedSet:money(0),currentTotalTaxSet:money(0)};
}
test("gross amounts, manual tax, residual cents and refunds reconcile to the frozen installment",()=>{
  for (const [gross,tax] of [[52350,3765],[122150,8786],[174500,12551],[10100,727]]) {
    const split=setup(gross,tax);
    assert.deepEqual(manualTaxSplit(details,p),split);
    const order=paymentOrder(split);
    const [service,taxLine]=order.lineItems.nodes;
    assert.equal(taxLine.title,"Sales tax included · 7.75%");
    assert.deepEqual(taxLine.originalUnitPriceSet,money(tax));
    assert.deepEqual(service.originalUnitPriceSet,money(gross-tax));
    order.lineItems.nodes.reverse();
    for(const refund of [0,10,gross]){
      order.totalRefundedSet=money(refund);
      assert.deepEqual(manualTaxCredit(p,split,order),{grandCents:gross,creditCents:gross-refund,
        netAdditionalTaxCents:0,keepsakeCreditCents:0,shippingCents:0});
    }
  }
});
test("missing or mismatched snapshots and changed Shopify lines or totals fail closed",()=>{
  const split=setup();
  assert.throws(()=>manualTaxSplit({...details,manualTaxPayments:{}},p));
  assert.throws(()=>manualTaxSplit({...details,customEvent:{}},p));
  assert.equal(manualTaxSplit({},p),null);
  for (const edit of [
    o=>o.totalPriceSet=money(52351), o=>o.totalPriceSet=money(52349), o=>o.totalTaxSet=money(1),
    o=>o.totalShippingPriceSet=money(1), o=>o.totalDiscountsSet=money(1), o=>o.lineItems.pageInfo.hasNextPage=true,
    o=>o.lineItems.nodes.push(o.lineItems.nodes[0]), o=>o.lineItems.nodes[0].taxable=true,
    o=>o.lineItems.nodes[0].quantity=2, o=>o.lineItems.nodes[1].requiresShipping=true,
    o=>o.lineItems.nodes[1].originalUnitPriceSet=money(3764), o=>o.lineItems.nodes[1].customAttributes=[],
    o=>o.lineItems.nodes[1].title="Other",o=>o.customAttributes=[],o=>o.lineItems.nodes[0].variant={id:"v"},
  ]) {
    const order=paymentOrder(split);
    edit(order);
    assert.throws(()=>manualTaxCredit(p,split,order));
    assert.throws(()=>verifyManualTaxDraft(p,split,order));
  }
  for(const edit of [o=>o.currentTotalTaxSet=money(1),o=>o.totalRefundedSet=money(99999),
    o=>o.totalReceivedSet=money(1),o=>o.lineItems.nodes[0].discountAllocations=[{}]]) {
    const order=paymentOrder(split);
    edit(order);
    assert.throws(()=>manualTaxCredit(p,split,order));
  }
});
test("creation, reopening and recovery all require an exact tax-inclusive draft",async()=>{
  setup();
  let saved, creates=0, change=false;
  const admin={graphql:async(q,{variables})=>{
    if(q.includes("draftOrderCreate")){
      creates++;
      assert.ok(variables.input.tags.includes("elunora-manual-sales-tax"));
      assert.equal(variables.input.lineItems.length,2);
      assert.ok(variables.input.lineItems.every(l=>l.quantity===1 && !l.requiresShipping && !l.taxable));
      saved=draft(variables.input);
      if(change) saved.totalTaxSet=money(1);
      return Response.json({data:{draftOrderCreate:{draftOrder:saved,userErrors:[]}}});
    }
    return Response.json({data:q.includes("draftOrders(")?{draftOrders:{nodes:[saved]}}:{draftOrder:saved}});
  }};
  const open=()=>invoice(admin,"shop","booking","prepayment");
  const recover=()=>recoverInvoice(admin,"shop","booking","payment");
  assert.equal(await open(),"https://example.invalid/pay");
  assert.equal(await open(),saved.invoiceUrl);
  saved.totalPriceSet=money(52351);
  await assert.rejects(open(),/owner review/);
  assert.equal(creates,1);
  setup();
  change=true;
  await assert.rejects(open(),/owner review/);
  assert.equal(p.status,"review");
  assert.ok(!p.invoiceUrl);
  await assert.rejects(recover(),/owner review/);
  saved.totalTaxSet=money(0);
  await recover();
  assert.equal(p.status,"ready");
  assert.equal(await open(),saved.invoiceUrl);
  delete details.manualTaxPayments;
  await assert.rejects(open(),/owner review/);
  await assert.rejects(recover(),/owner review/);
});

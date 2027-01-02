import test from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { build } from "esbuild";

async function load(entry) {
  const result = await build({entryPoints:[entry], bundle:true, platform:"node", format:"cjs", packages:"external", write:false});
  const module = {exports:{}};
  new Function("require","module","exports",result.outputFiles[0].text)(createRequire(import.meta.url),module,module.exports);
  return module.exports;
}
const {refreshContract, applyContractSignature, applyProviderSignature} = await load("app/booking-contract.server.ts");
const {contractReadyForPayment, contractPlainText, contractPrintHtml} = await load("app/booking-contract.ts");
const {contractPdfDefinition} = await load("app/contract-pdf.ts");

const booking = {
  id:"example-quote", customerName:"Sample Client", customerEmail:"client@example.invalid",
  venue:"Test venue", weddingDate:"2030-06-01", totalCents:174500, balanceDueDate:"2030-05-25",
};
function details(full) {
  return {
    currency:"USD", prepaymentPercent:30, phone:"+15555550100", preferredStartTime:"17:00",
    guests:190, addons:[], customEvent:{
      type:"Birthday", name:"Test celebration", start:"17:00", end:"22:00", durationMinutes:300,
      inclusions:"Personalized design, digital photos and travel", priceTerms:"201 to 250 guests cost $2,045.", holdMinutes:1440,
    },
    agreement:{
      text:"Owner-approved booking terms.", version:3, signatureRequired:true, preparedAt:"2030-01-01T12:00:00Z",
      fields:{mailingAddress:"2 Test Street", specialTerms:"Approval by email"},
      ...(full ? {eventTemplate:{
        enabled:true, providerLegalName:"Sample Studio LLC", providerAddress:"1 Example Street",
        providerEmail:"studio@example.invalid", providerPhone:"+15555550101", backupDeletionPeriod:"Sample policy",
      }} : {}),
    },
  };
}
function signatures(contract) {
  const form = new FormData();
  for (const [key,value] of Object.entries({
    contractHash:contract.hash, signatureName:"Sample Client", signatureConsent:"yes",
    providerName:"Example Owner", providerTitle:"Owner", providerConsent:"yes",
  })) form.set(key,value);
  return form;
}

test("included tax is part of the signed total, retainer and balance in every short contract copy", () => {
  const d = details(false);
  d.customEvent.includedTaxBps = 775;
  const c = refreshContract(booking,d);
  applyContractSignature(booking,d,signatures(c));
  for (const copy of [contractPlainText(c),contractPrintHtml(c),JSON.stringify(contractPdfDefinition(c))]) {
    for (const item of ["Service subtotal","$1,619.49","Sales tax included (7.75%)","$125.51",
      "Booking total including sales tax","$1,745.00","Retainer (30%)","$523.50","$1,221.50"]) {
      assert.ok(copy.includes(item), "Missing tax-inclusive detail: "+item);
    }
    assert.doesNotMatch(copy,/additional tax|plus any applicable tax|tax is calculated/i);
  }
  d.customEvent.includedTaxBps = 800;
  const revised = refreshContract(booking,d);
  assert.notEqual(revised.hash,c.hash);
  assert.equal(contractReadyForPayment(revised),false);
  assert.equal(d.agreement.contractHistory[0].document.customEvent.includedTaxBps,775);
});

test("tax-inclusive full payments and revisions never add more tax at checkout", () => {
  for (const paid of [0,52350,booking.totalCents]) {
    const d = details(false);
    d.customEvent.includedTaxBps = 775;
    if (paid) d.adjustmentPaidCents = paid;
    else d.prepaymentPercent = 100;
    const c = refreshContract(booking,d);
    for (const copy of [contractPlainText(c),contractPrintHtml(c),JSON.stringify(contractPdfDefinition(c))]) {
      assert.doesNotMatch(copy,/additional tax|plus any applicable tax|tax is calculated/i);
      assert.match(copy,/Sales tax included/);
      assert.ok(copy.includes(!paid ? "Full payment (100%)" : paid === booking.totalCents ? "Paid in full" : "$1,221.50"));
    }
  }
  const full = details(true);
  full.customEvent.includedTaxBps = 775;
  assert.throws(()=>refreshContract(booking,full),/short custom agreement/);
});

for (const full of [false,true]) {
  const mode = full ? "full" : "legacy";
  test(mode+" optional guests of honor are separate from the client and signer", () => {
    const d = details(full);
    const original = refreshContract(booking,d);
    applyContractSignature(booking,d,signatures(original));
    if (full) applyProviderSignature(booking,d,signatures(original));
    for (const empty of [[], ["", " "]]) {
      d.customEvent.celebrants = empty;
      assert.equal(refreshContract(booking,d),original);
      assert.ok(contractReadyForPayment(original));
      assert.doesNotMatch(contractPlainText(original), /Celebrating/);
    }
    d.customEvent.celebrants = ["Alex"];
    const first = refreshContract(booking,d);
    assert.equal(contractReadyForPayment(first),false);
    assert.match(contractPlainText(first),/Celebrating: Alex\n/);
    d.customEvent.celebrants.push("Jordan");
    const both = refreshContract(booking,d);
    assert.notEqual(first.hash,both.hash);
    assert.deepEqual(first.document.customEvent.celebrants,["Alex"]);
    applyContractSignature(booking,d,signatures(both));
    assert.equal(both.document.customerName,booking.customerName);
    assert.equal(both.signature.name,booking.customerName);
    assert.match(contractPlainText(both),/Celebrating: Alex & Jordan/);
    assert.match(contractPrintHtml(both),/Celebrating[^]*?Alex &amp; Jordan/);
    assert.match(JSON.stringify(contractPdfDefinition(both)),/Celebrating.*?Alex & Jordan/);
    assert.equal(d.agreement.contractHistory[0].hash,original.hash);
  });
  test(mode+" custom event presents the same schedule, scope and price in print, PDF and text", () => {
    const d = details(full);
    const c = refreshContract(booking,d);
    assert.ok(!Object.hasOwn(c.document.customEvent,"includedTaxBps"));
    for (const copy of [contractPlainText(c), contractPrintHtml(c), JSON.stringify(contractPdfDefinition(c))]) {
      assert.doesNotMatch(copy,/Sales tax included|Service subtotal|Booking total including sales tax/i);
      assert.match(copy,/additional tax|tax is calculated/i);
      for (const item of ["Birthday","Test celebration","5:00 PM","10:00 PM","5 hours","2 Test Street",
        "Approval by email",d.customEvent.inclusions,d.customEvent.priceTerms,"$1,745.00","$523.50","$1,221.50"]) {
        assert.ok(copy.includes(item), "Missing in "+mode+" contract: "+item);
      }
      assert.doesNotMatch(copy,/wedding|four booked hours|4 hours|12-pack|\$79 upgrade|miles \$50|\$\[ \]/i);
    }
    if (full) {
      assert.equal(c.document.serviceAgreement.sections.length,20);
      assert.deepEqual(c.document.serviceAgreement.missingFields,[]);
    } else {
      assert.equal(c.document.termsText,d.agreement.text);
    }
  });
  test(mode+" agreement preserves signed copies and requires new consent to changed terms", () => {
    const d = details(full);
    const original = refreshContract(booking,d);
    const form = signatures(original);
    applyContractSignature(booking,d,form);
    assert.equal(contractReadyForPayment(original),!full);
    if (full) applyProviderSignature(booking,d,form);
    assert.ok(contractReadyForPayment(original));
    d.customEvent.holdMinutes = 60;
    assert.equal(refreshContract(booking,d).hash,original.hash);
    d.customEvent.priceTerms = "Revised pricing";
    const changed = refreshContract(booking,d);
    assert.notEqual(changed.hash,original.hash);
    assert.equal(contractReadyForPayment(changed),false);
    assert.equal(d.agreement.contractHistory[0].hash,original.hash);
    assert.doesNotMatch(contractPlainText(original),/Revised pricing/);
    assert.throws(()=>applyContractSignature(booking,d,form),/changed/);
  });
  test(mode+" revisions apply the original payment without collecting a second retainer", () => {
    const d = details(full);
    const original = refreshContract(booking,d);
    applyContractSignature(booking,d,signatures(original));
    if (full) applyProviderSignature(booking,d,signatures(original));
    const paid = {...booking,paidCents:52350};
    assert.equal(refreshContract(paid,d).hash,original.hash);
    d.adjustmentPaidCents = paid.paidCents;
    d.finalGuests = 210;
    const increased = {...paid,totalCents:204500};
    const revision = refreshContract(increased,d);
    assert.equal(revision.document.balanceCents,152150);
    assert.equal(contractReadyForPayment(revision),false);
    assert.equal(d.agreement.contractHistory[0].hash,original.hash);
    for (const copy of [contractPlainText(revision),contractPrintHtml(revision),JSON.stringify(contractPdfDefinition(revision))]) {
      for (const text of ["Payments already credited","$523.50","Remaining balance","$1,521.50","2030-05-25"]) {
        assert.ok(copy.includes(text), "Missing revised amount or deadline: "+text);
      }
      assert.doesNotMatch(copy,/30%|\$613\.50|\$1,431\.50|pay the prepayment|full booking amount/i);
    }
    applyContractSignature(increased,d,signatures(revision));
    if (full) applyProviderSignature(increased,d,signatures(revision));
    assert.ok(contractReadyForPayment(refreshContract({...increased,paidCents:204500},d)));
    assert.equal(d.agreement.contract.hash,revision.hash);
    const settled = refreshContract({...paid,totalCents:52350},d);
    assert.equal(settled.document.balanceCents,0);
    assert.match(contractPlainText(settled),/Paid in full/);
    assert.doesNotMatch(contractPlainText(settled),/balance is due|due 2030-05-25|pay the prepayment/i);
    assert.throws(()=>refreshContract({...paid,totalCents:52349},d),/Review payments/);
  });
}

test("legacy custom events requiring full payment show only one payment option", () => {
  const d = details(false);
  d.prepaymentPercent = 100;
  const c = refreshContract(booking,d);
  for (const copy of [contractPlainText(c),contractPrintHtml(c),JSON.stringify(contractPdfDefinition(c))]) {
    assert.match(copy,/Full payment is due/);
    assert.doesNotMatch(copy,/retainer|or the full booking amount|balance deadline/i);
  }
});

test("custom-event timing supports partial hours and makes overnight closing explicit", () => {
  const d = details(true);
  Object.assign(d.customEvent,{type:"Corporate",start:"22:00",end:"00:30",durationMinutes:150});
  const c = refreshContract(booking,d);
  assert.match(c.document.termsText,/Corporate — Test celebration/);
  assert.match(c.document.termsText,/12:30 AM \(next day\)/);
  assert.match(c.document.termsText,/2 hours 30 minutes/);
});
test("custom-event signing waits for missing fields and rejects the old copy after completion", () => {
  const d = details(true);
  delete d.agreement.fields.mailingAddress;
  const original = refreshContract(booking,d);
  const form = signatures(original);
  assert.throws(()=>applyContractSignature(booking,d,form),/Customer mailing address/);
  d.agreement.fields.mailingAddress = "3 Example St";
  const completed = refreshContract(booking,d);
  assert.notEqual(completed.hash,original.hash);
  assert.throws(()=>applyContractSignature(booking,d,form),/changed/);
  assert.equal(applyContractSignature(booking,d,signatures(completed)).alreadySigned,false);
});
test("custom wedding keeps wedding entitlements with the agreed hours", () => {
  const d = details(true);
  d.customEvent.type = "Wedding";
  const c = refreshContract(booking,d);
  assert.match(c.document.termsText,/Wedding — Test celebration/);
  assert.match(c.document.termsText,/12 finished/);
  assert.doesNotMatch(c.document.termsText,/four booked hours|4 hours/);
});

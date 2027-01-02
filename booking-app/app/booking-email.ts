import { includedTaxCents, taxRateLabel } from "./included-tax";
import { serviceWindow, type CustomEventDetails } from "./custom-event";
const darkRules=[
 ['.email-page','background-color:#22251F!important;'],
 ['.email-card,.email-content','background-color:#30342B!important;border-color:#626754!important;'],
 ['.email-header,.email-button','background-color:#454734!important;border-color:#777D60!important;'],
 ['.email-summary,.email-footer','background-color:#3B4033!important;'],
 ['.email-text,.email-text a','color:#F4F1E5!important;'],
 ['.email-muted,.email-muted a','color:#D3D4C3!important;'],
 ['.email-rule','border-color:#626754!important;'],
 ['.email-button a','color:#FFFEFA!important;']
];
const darkStyles=darkRules.map(([selector,rule])=>`${selector}{${rule}}`).join('');
const outlookDarkStyles=darkRules.map(([selector,rule])=>`${selector.split(',').flatMap(s=>['[data-ogsc] '+s,'[data-ogsb] '+s]).join(',')}{${rule}}`).join('');
export const emailStyles=`:root{color-scheme:light dark;supported-color-schemes:light dark;}a[x-apple-data-detectors],#MessageViewBody a{color:inherit!important;text-decoration:none!important;font:inherit!important;}@media(prefers-color-scheme:dark){${darkStyles}}${outlookDarkStyles}`;
const escape=(s:string)=>s.replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"})[c]!);
export function bookingEmail(kind:string,b:{customerName:string;weddingDate:string;balanceDueDate:string|null;totalCents:number;paidCents:number;status:string},d:{customEvent?:CustomEventDetails;followupStopUrl?:string;keepsakes?:{subtotalCents:number};keepsakeReceipts?:Record<string,{creditCents:number}>;gallery?:{url:string};currency:string;quoteReview?:{notes:string};changeRequest?:{kind:string;status:string;offeredDate?:string}},link:string){
 const money=(n:number)=>new Intl.NumberFormat('en-US',{style:'currency',currency:d.currency}).format(n/100);
 const date=(s:string|null)=>{if(!s)return 'See your booking';const parsed=new Date(s+'T12:00:00Z');return Number.isNaN(parsed.getTime())?s:new Intl.DateTimeFormat('en-US',{month:'long',day:'numeric',year:'numeric',timeZone:'UTC'}).format(parsed);};
 const left=Math.max(0,b.totalCents-b.paidCents),remaining=money(left);
 let subject='Your Atelier Elunora wedding balance',heading='A little closer to your day.',eyebrow='YOUR WEDDING BOOKING',message='Your remaining balance is ready to review. Everything you need is in your private booking page.',label='View your booking';
 let rows:[string,string][]=[['Celebration date',date(b.weddingDate)],['Remaining balance',remaining]];
 let note=left&&b.balanceDueDate?'Balance due '+date(b.balanceDueDate)+'. Shopify shows any additional tax at checkout.':'';
 if(kind==='confirmation'){subject='Your Atelier Elunora wedding booking is confirmed';heading='Your date is beautifully reserved.';eyebrow='BOOKING CONFIRMED';message='We’re delighted to be part of your celebration. Your booking details and agreement are together in your private wedding studio.';rows=[['Celebration date',date(b.weddingDate)],['Booking total',money(b.totalCents)],['Payment received',money(b.paidCents)],['Remaining balance',left?remaining:'Paid in full']];}
 if(kind==='quote'){subject='Your Atelier Elunora quote is ready to review';heading='Made for your celebration.';eyebrow='YOUR PERSONAL QUOTE';message='Your proposed experience is ready. Review your quote and agreement before accepting. Your date is not reserved.';label='Review your quote';rows=[['Proposed date',date(b.weddingDate)],['Proposed total',money(b.totalCents)]];note=d.quoteReview?.notes||'';}
 if(kind==='change'){subject='Your Atelier Elunora booking change has been reviewed';heading='An update for your celebration.';eyebrow='BOOKING UPDATE';message=`Your ${d.changeRequest?.kind||'booking change'} request was ${d.changeRequest?.status||'reviewed'}. Review the details in your private booking page.`;rows=[['Current date',date(b.weddingDate)],['Booking status',b.status.replace(/_/g,' ')]];note=b.status==='cancelled'?'No refund has been transferred by this notification. Atelier Elunora will review any refund under your saved policy.':'';}
 if(kind==='change'&&d.changeRequest?.status==='offered'){subject='A new date for your Atelier Elunora booking';heading='A new possibility for your day.';eyebrow='A DATE FOR YOU';message='We have an alternative date for you to consider. Your current date stays reserved until you accept; availability is checked again at acceptance.';label='Review the date offer';rows=[['Current date',date(b.weddingDate)],['Offered date',date(d.changeRequest.offeredDate||null)]];note='';}
 if(kind==='gallery'){subject='Your Atelier Elunora event gallery is ready';heading='A home for your memories.';eyebrow='YOUR PRIVATE EVENT GALLERY';message='Your gallery is ready for your celebration. Photos will appear here when available. The Booking tab keeps your event details, payments and available change requests together.';label='Open your event gallery';rows=[['Celebration date',date(b.weddingDate)]];note='Sign in with the email you used to book.';if(!d.gallery?.url)throw Error('Gallery invitation is not ready');link=d.gallery.url;}
 if(kind==='lead_followup_1'||kind==='lead_followup_2'){
   subject=kind==='lead_followup_1'?'Your Atelier Elunora wedding inquiry':'A final note about your wedding inquiry';
   heading=kind==='lead_followup_1'?'Your celebration, whenever you’re ready.':'Still planning your celebration?';
   eyebrow='YOUR WEDDING INQUIRY';
   message=kind==='lead_followup_1'?'You saved your details with us and haven’t completed your booking. Continue when you’re ready, or reply if you would like a little help.':'This is our last automatic follow-up about this inquiry. You can continue planning below or reply with any questions.';
   label='Continue your booking';rows=b.weddingDate?[['Requested date',date(b.weddingDate)]]:[];
   note='Your date is not confirmed. Availability is checked again before payment. No payment has been collected by this email.';
 }
 if(kind==='confirmation'&&d.keepsakes){
   rows=[['Celebration date',date(b.weddingDate)],['Wedding service total',money(b.totalCents)],['Paid toward wedding',money(b.paidCents)],['Remaining wedding balance',left?remaining:'Paid in full'],['Keepsakes paid',money(Object.values(d.keepsakeReceipts||{}).reduce((n,r)=>n+r.creditCents,0))]];
   note+=(note?' ':'')+'Your keepsake purchase is separate from the wedding balance. Shipping and tax are itemized on your Shopify receipt.';
 }
 if (d.customEvent) {
   if (kind === "balance") {
     subject = "Your Atelier Elunora event balance";
     eyebrow = "YOUR EVENT BOOKING";
   }
   if (kind === "confirmation") {
     subject = "Your Atelier Elunora event booking is confirmed";
     heading = "Your date is reserved.";
     message = "We’re delighted to be part of your celebration. You can review your agreement, payment history and event details through your private booking link.";
   }
   const rate = d.customEvent.includedTaxBps;
   if (rate && (kind === "balance" || kind === "confirmation")) {
     const tax = includedTaxCents(b.totalCents, rate);
     rows = [
       ["Celebration date", date(b.weddingDate)],
       ["Service before tax", money(b.totalCents - tax)],
       ["Sales tax (" + taxRateLabel(rate) + ")", money(tax)],
       ["Total including tax", money(b.totalCents)],
       ["Payment received", money(b.paidCents)],
       ["Remaining balance", left ? remaining : "Paid in full"],
     ];
     note = left && b.balanceDueDate ? "Balance due " + date(b.balanceDueDate) + ". Sales tax is included." : "Sales tax is included.";
   }
   rows.unshift(["Event", d.customEvent.name], ["Service time", serviceWindow(d.customEvent)]);
   if (d.customEvent.celebrants?.length) rows.splice(1, 0, ["Celebrating", d.customEvent.celebrants.join(" & ")]);
 }
 const expiry=kind.startsWith('lead_followup_')?'This private inquiry link expires in 14 days.':kind==='gallery'?'Your gallery is private and requires sign-in.':'This private link expires in 30 days.';
 const summary=rows.map(([name,value])=>`${name}: ${value}`).join('\n');
 const rowHtml=rows.map(([name,value],i)=>`<tr><th class="email-muted email-rule" scope="row" align="left" style="padding:14px 0;${i?'border-top:1px solid #DDD9CB;':''}font:14px/1.5 Arial,sans-serif;font-weight:normal;color:#666854;">${escape(name)}</th><td class="email-text email-rule" align="right" style="padding:14px 0 14px 16px;${i?'border-top:1px solid #DDD9CB;':''}font:16px/1.5 Georgia,serif;color:#454734;">${escape(value)}</td></tr>`).join('');
 const html=`<!doctype html><html lang="en" dir="ltr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light dark"><meta name="supported-color-schemes" content="light dark"><meta name="format-detection" content="date=no,telephone=no,address=no,email=no"><style>${emailStyles}</style><title>${escape(subject)}</title></head><body class="email-page" style="margin:0;padding:0;background:#F4F2ED;"><div lang="en" dir="ltr"><div style="display:none;max-height:0;overflow:hidden;mso-hide:all;">${escape(heading+' '+date(b.weddingDate))}</div><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="email-page" bgcolor="#F4F2ED" style="background:#F4F2ED;"><tr><td align="center" style="padding:32px 16px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="email-card" bgcolor="#FFFEFA" style="max-width:600px;background:#FFFEFA;border:1px solid #DDD9CB;"><tr><td class="email-header" bgcolor="#454734" align="center" style="padding:30px 28px;background:#454734;border-bottom:1px solid #454734;"><img src="https://cdn.shopify.com/s/files/1/1017/1069/2640/files/atelier-elunora-main-logo-web.png?v=1790015151" alt="Atelier Elunora" width="150" style="display:block;width:150px;max-width:100%;height:auto;border:0;"></td></tr><tr><td class="email-content email-text" bgcolor="#FFFEFA" style="padding:36px 28px 28px;color:#454734;"><p class="email-muted" style="margin:0 0 16px;font:11px/1.6 Arial,sans-serif;letter-spacing:2px;color:#666854;">${eyebrow}</p><h1 class="email-text" style="margin:0 0 24px;font:normal 34px/1.18 Georgia,serif;color:#454734;">${heading}</h1><p class="email-text" style="margin:0 0 12px;font:16px/1.7 Arial,sans-serif;">Hello ${escape(b.customerName)},</p><p class="email-text" style="margin:0;font:16px/1.7 Arial,sans-serif;">${escape(message)}</p>${rows.length?`<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="email-summary" bgcolor="#F0EFE5" style="margin-top:28px;background:#F0EFE5;"><tr><td style="padding:8px 20px;"><table width="100%" cellpadding="0" cellspacing="0" border="0" aria-label="Event summary">${rowHtml}</table></td></tr></table>`:""}${note?`<p class="email-muted" style="margin:16px 0 0;font:14px/1.7 Arial,sans-serif;color:#666854;white-space:pre-line;">${escape(note)}</p>`:''}<table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin-top:28px;"><tr><td class="email-button" bgcolor="#454734" align="center" style="background:#454734;"><a href="${escape(link)}" style="display:inline-block;padding:16px 24px;border:1px solid #454734;font:bold 15px/1.5 Arial,sans-serif;color:#FFFEFA;text-decoration:none;">${label}</a></td></tr></table><p class="email-muted" style="margin:16px 0 0;font:13px/1.6 Arial,sans-serif;color:#666854;">${expiry}</p><p class="email-text" style="margin:28px 0 0;font:16px/1.7 Georgia,serif;">Warmly,<br>Atelier Elunora</p></td></tr><tr><td class="email-footer email-rule" bgcolor="#F0EFE5" style="padding:22px 28px;border-top:1px solid #DDD9CB;background:#F0EFE5;"><p class="email-muted" style="margin:0;font:13px/1.7 Arial,sans-serif;color:#666854;">Here to help you plan your celebration.<br><a href="mailto:support@atelierelunora.com" style="color:#454734;text-decoration:underline;">support@atelierelunora.com</a></p>${d.followupStopUrl?`<p class="email-muted" style="margin:14px 0 0;font:13px/1.7 Arial,sans-serif;color:#666854;"><a href="${escape(d.followupStopUrl)}" style="color:inherit;text-decoration:underline;">Stop inquiry follow-ups</a><br>Atelier Elunora, LLC · 23379 St Andrews Drive<br>Columbia Station, OH 44028</p>`:""}</td></tr></table></td></tr></table></div></body></html>`;
 return {subject,plainText:`Hello ${b.customerName},\n\n${heading}\n${message}\n\n${summary}\n${note?note+'\n':''}\n${label}: ${link}\n${expiry}\n\nWarmly,\nAtelier Elunora\nsupport@atelierelunora.com${d.followupStopUrl?"\n\nStop inquiry follow-ups: "+d.followupStopUrl+"\nAtelier Elunora, LLC · 23379 St Andrews Drive, Columbia Station, OH 44028":""}`,html};
}

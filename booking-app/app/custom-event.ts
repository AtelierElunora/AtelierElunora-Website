import { parseIncludedTaxRate } from "./included-tax";

// Only owner-created quotes carry this snapshot. Ordinary storefront bookings use
// the existing package and add-on rules.
export type CustomEventDetails = {
  type: string;
  name: string;
  celebrants?: string[];
  start: string;
  end: string;
  durationMinutes: number;
  inclusions: string;
  priceTerms: string;
  holdMinutes: number;
  includedTaxBps?: number;
};

export const eventTypes = [
  "Birthday", "Anniversary", "Corporate", "Wedding", "Shower",
  "Graduation", "School event", "Other",
] as const;
export const holdOptions = [
  [15, "15 minutes"], [60, "1 hour"], [360, "6 hours"],
  [1440, "24 hours"], [2880, "48 hours"], [4320, "72 hours"],
] as const;

function clockMinutes(time: string) {
  if (!/^([01]\d|2[0-3]):[0-5]\d$/.test(time)) throw Error("Enter a valid start and end time.");
  return Number(time.slice(0, 2)) * 60 + Number(time.slice(3));
}

export function durationMinutes(start: string, end: string) {
  const duration = (clockMinutes(end) - clockMinutes(start) + 1440) % 1440;
  if (!duration) throw Error("Choose different start and end times.");
  return duration;
}

export function displayTime(time: string) {
  const hour = Math.floor(clockMinutes(time) / 60);
  return (hour % 12 || 12) + ":" + time.slice(3) + (hour < 12 ? " AM" : " PM");
}

export function serviceDuration(minutes: number) {
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  return [
    hours && hours + (hours === 1 ? " hour" : " hours"),
    rest && rest + (rest === 1 ? " minute" : " minutes"),
  ].filter(Boolean).join(" ");
}

export function serviceWindow(event: Pick<CustomEventDetails, "start" | "end" | "durationMinutes">) {
  return displayTime(event.start) + " – " + displayTime(event.end)
    + (event.end < event.start ? " next day" : "")
    + " (" + serviceDuration(event.durationMinutes) + ")";
}

export function cleanText(raw: unknown, label: string, max: number, required = false) {
  const value = String(raw ?? "").normalize("NFC").replace(/\r\n?/g, "\n").trim();
  if (required && !value) throw Error("Enter " + label + ".");
  const unsupported = Array.from(value).some(ch => {
    const code = ch.charCodeAt(0);
    return (code < 32 && code !== 9 && code !== 10) || code === 127;
  });
  if (value.length > max || unsupported)
    throw Error("Check " + label + " for unsupported characters or more than " + max + " characters.");
  return value;
}

export function readCelebrants(form: FormData) {
  return ["celebrant1", "celebrant2"].map(key => {
    const person = cleanText(form.get(key), "each guest of honor’s name", 120);
    if (/\n|\t/u.test(person)) throw Error("Enter each guest of honor on one line.");
    return person;
  }).filter(Boolean);
}

export function readCustomEvent(form: FormData): CustomEventDetails {
  const type = eventTypes.find(t => t === form.get("eventType"));
  if (!type) throw Error("Choose an event type.");
  const start = String(form.get("start") || ""), end = String(form.get("end") || "");
  const holdMinutes = Number(form.get("holdMinutes"));
  if (!holdOptions.some(([minutes]) => minutes === holdMinutes)) throw Error("Choose a date hold length.");
  const name = cleanText(form.get("eventName"), "the event name", 180, true);
  if (name.includes("\n")) throw Error("Enter the event name on one line.");
  const celebrants = readCelebrants(form);
  const inclusive = form.get("includeSalesTax") === "yes";
  if ((form.has("includeSalesTax") && !inclusive) || (!inclusive && form.get("includedTaxRate")))
    throw Error("Confirm how you want sales tax charged for this booking.");
  return {
    ...(inclusive ? { includedTaxBps: parseIncludedTaxRate(String(form.get("includedTaxRate") ?? "")) } : {}),
    ...(celebrants.length ? { celebrants } : {}),
    type, name, start, end, durationMinutes: durationMinutes(start, end), holdMinutes,
    inclusions: cleanText(form.get("inclusions"), "the included services", 3000, true),
    priceTerms: cleanText(form.get("priceTerms"), "guest count and price terms", 2000),
  };
}

/**
 * Ved chatbot · what kind of message is this? Decided on the server before any AI call, so greetings and
 * fee questions cost nothing and fee questions always get the official links (owner's decision D5).
 *
 *   greeting  the whole message is a hello / thanks / ok / bye (at most 6 words)    → fixed reply, no AI
 *   fees      asks about the program (course / tuition) fee, the hostel fee or the
 *             total cost                                                            → links to the program pages, no AI
 *   question  everything else                                                       → one AI call over the FAQ
 *
 * Not "fees": the application fee, the seat-blocking fee, refunds, loans and scholarships. The team's FAQ sheet
 * answers those itself (FAQ-025, FAQ-045, FAQ-047, FAQ-048, FAQ-039…), so they go to the FAQ like any question.
 *
 * Data structure: Set lookups per word → O(n) in the message length. Not used: asking the AI to classify first
 * (a second paid call per message; the old bot did this).
 */
import { hasDevanagari, squeeze, words } from "./text";

export type VedKind = "greeting" | "fees" | "question";

const GREETING: ReadonlySet<string> = new Set(
  [
    "hi", "hello", "helo", "hey", "heya", "hola", "yo", "namaste", "namaskar", "namaskaram", "pranam", "ved", "there", "sir", "mam", "maam",
    "thanks", "thank", "you", "thankyou", "thanku", "thx", "ty", "dhanyavaad", "dhanyawad", "dhanyavad", "shukriya",
    "ok", "okay", "okie", "bye", "goodbye", "tata", "good", "morning", "afternoon", "evening", "night", "gm", "gn",
    // "thanks a lot for the help", "ok got it", "theek hai": small talk that should not land in the unanswered list
    "for", "the", "info", "information", "help", "very", "much", "so", "a", "lot", "great", "nice", "cool", "got", "it",
    "yes", "no", "hmm", "ji", "theek", "thik", "hai", "accha", "acha", "achha", "haan", "ha",
    "how", "are", "doing", "kaise", "kaisa", "ho", "whats", "up", "sup",
    "नमस्ते", "नमस्कार", "धन्यवाद", "शुक्रिया", "हेलो", "हाय",
  ].map((w) => squeeze(w.normalize("NFKC"))),
);

/** Words that ask about money for the program or the hostel. */
const FEE: ReadonlySet<string> = new Set([
  "fee", "fees", "fess", "feez", "phees", "tuition", "tution", "cost", "costs", "costing", "price", "prices", "pricing", "charges",
  "kharcha", "kharch", "kharche", "expense", "expenses", "paisa", "paise", "rent",
  "फीस", "फ़ीस", "शुल्क", "खर्च", "खर्चा", "पैसा", "पैसे",
].map((w) => w.normalize("NFKC")));

/** With one of these the question is about something the FAQ sheet answers itself. */
const FAQ_FEE_TOPIC: ReadonlySet<string> = new Set([
  "application", "apply", "applying", "form", "registration", "register", "vsat", "exam", "test",
  "seat", "blocking", "block", "booking", "token",
  "refund", "refunds", "refundable", "refunded", "wapas", "vapas",
  "loan", "loans", "emi", "emis", "finance", "financing", "installment", "installments", "instalment", "instalments",
  "scholarship", "scholarships", "waiver",
  "आवेदन", "रिफंड", "लोन", "छात्रवृत्ति", "स्कॉलरशिप",
].map((w) => w.normalize("NFKC")));

/** greeting | fees | question. O(n). Non-strings and empty text count as a greeting (nothing to answer). */
export function detectKind(text: unknown): VedKind {
  if (typeof text !== "string") return "greeting";
  const ws = words(text);
  if (ws.length === 0) return "greeting"; // only emoji or punctuation
  if (ws.length <= 6 && ws.every((w) => GREETING.has(squeeze(w)))) return "greeting";
  if (ws.some((w) => FEE.has(w)) && !ws.some((w) => FAQ_FEE_TOPIC.has(w))) return "fees";
  return "question";
}

/** Hinglish / Hindi function words: two of them (or any Devanagari) mean the student is not writing English. */
const HINGLISH: ReadonlySet<string> = new Set([
  "hai", "hain", "kya", "kaise", "kaisa", "kaisi", "kitna", "kitni", "kitne", "kab", "kahan", "kaha", "kyu", "kyun", "kyon", "kaun",
  "mujhe", "mujhko", "mera", "meri", "mere", "hum", "humein", "aap", "tum", "nahi", "nahin", "haan", "hoga", "hogi", "hota", "hoti",
  "chahiye", "batao", "bataiye", "bata", "karna", "karu", "karun", "karein", "milega", "milegi", "lagega", "lagegi", "liye", "wala", "wali",
  "aur", "ya", "se", "ko", "ka", "ki", "ke", "mein", "par", "bhi", "toh", "kuch", "sab", "bhai", "yaar",
]);

/** "hinglish" when the reply should be in Hinglish (Roman script), else "english". O(n). */
export function replyLanguage(text: unknown): "english" | "hinglish" {
  if (typeof text !== "string") return "english";
  if (hasDevanagari(text)) return "hinglish";
  let hits = 0;
  for (const w of words(text)) if (HINGLISH.has(w) && ++hits >= 2) return "hinglish";
  return "english";
}

import { describe, expect, it } from "vitest";
import { detectKind, replyLanguage } from "./intent";

describe("detectKind · greeting", () => {
  it.each(["hi", "Hello!", "heyyy", "Namaste", "thanks", "Thank you so much", "ok", "okk thanks", "bye", "good morning Ved",
    "thanks a lot for the help", "ok got it", "theek hai", "hey how are you?", "kaise ho", "are you there", "नमस्ते", "धन्यवाद", "👋", "!!!", "",
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" /* one repeated letter: junk, answered for free instead of an AI call */])("%s", (t) => {
    expect(detectKind(t)).toBe("greeting");
  });
  it("a greeting followed by a real question is a question", () => {
    expect(detectKind("hi, what is VSAT?")).toBe("question");
    expect(detectKind("hello is JEE mandatory")).toBe("question");
    expect(detectKind("how are the placements?")).toBe("question");
    expect(detectKind("how to apply")).toBe("question");
  });
  it("non-strings count as a greeting (nothing to answer)", () => {
    for (const v of [null, undefined, 7, {}]) expect(detectKind(v)).toBe("greeting");
  });
});

describe("detectKind · fees (program / hostel fee → official links, no AI)", () => {
  it.each([
    "What is the fee?", "fees kitni hai", "Total cost of the program?", "tuition fee for Pune campus", "hostel fees?",
    "hostel charges batao", "kitna kharcha hoga", "kitne paise lagenge", "fee structure please", "FEES", "hostel rent kitna hai",
    "फीस कितनी है", "हॉस्टल का खर्चा",
  ])("%s", (t) => expect(detectKind(t)).toBe("fees"));
});

describe("detectKind · fee topics the FAQ sheet answers itself stay questions", () => {
  it.each([
    "What is the application fee?", "VSAT registration fee kitni hai", "What is the seat-blocking fee?", "Is the seat blocking fee refundable?",
    "fee refund policy", "Can I pay the fees with an education loan?", "EMI option for fees?", "Does the scholarship cover hostel and mess fees?",
    "fee waiver milega kya", "exam fee?",
  ])("%s", (t) => expect(detectKind(t)).toBe("question"));
});

describe("detectKind · ordinary questions", () => {
  it.each(["What is VSAT?", "Is JEE mandatory?", "Where is the Gurugram campus?", "placement kaisa hai", "Is hostel available for girls?",
    "coffee machine hai kya campus me", "feel of the campus?"])("%s", (t) => expect(detectKind(t)).toBe("question"));
});

describe("replyLanguage", () => {
  it("English stays English", () => {
    expect(replyLanguage("What is the fee for the Pune campus?")).toBe("english");
    expect(replyLanguage("hi")).toBe("english");
    expect(replyLanguage("")).toBe("english");
    expect(replyLanguage(null)).toBe("english");
  });
  it("Hinglish needs two Hinglish words; Devanagari always counts", () => {
    expect(replyLanguage("fees kitni hai")).toBe("hinglish");
    expect(replyLanguage("mujhe hostel ke baare mein batao")).toBe("hinglish");
    expect(replyLanguage("फीस कितनी है")).toBe("hinglish");
    expect(replyLanguage("Is the par score high?")).toBe("english");
  });
});

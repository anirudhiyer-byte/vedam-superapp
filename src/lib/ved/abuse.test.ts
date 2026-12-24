import { describe, expect, it } from "vitest";
import { hasAbuse } from "./abuse";
import { squeeze, words } from "./text";

describe("words", () => {
  it("lower-cases, keeps every script, drops punctuation", () => {
    expect(words("Hello, VSAT kab hai?")).toEqual(["hello", "vsat", "kab", "hai"]);
    expect(words("फीस कितनी है?")).toEqual(["फीस", "कितनी", "है"]);
    expect(words("  ...  !!! 👋")).toEqual([]);
  });
  it("look-alike signs become letters only inside a word that has a letter", () => {
    expect(words("sh1t @ss 5hit", { lookAlikes: true })).toEqual(["shit", "ass", "shit"]);
    expect(words("455 10 2027", { lookAlikes: true })).toEqual(["455", "10", "2027"]);
    expect(words("sh1t")).toEqual(["sh1t"]);
  });
  it("squeeze: runs of one character become one", () => {
    expect(squeeze("fuuuuck")).toBe("fuck");
    expect(squeeze("hiii")).toBe("hi");
    expect(squeeze("abc")).toBe("abc");
  });
});

describe("hasAbuse · catches", () => {
  const bad = [
    "fuck you", "FUCK", "you are a bitch", "this is bullshit", "what the fuuuuck", "f u c k off", "f.u.c.k", "sh1t college",
    "fucking useless", "mother fucker", "motherfuckers", "a$$hole", "ass hole",
    "chutiya bot", "tu chutiya hai", "chutiyapa mat kar", "madarchod", "madar chod", "bhenchod", "behen chod", "bsdk", "bkl",
    "bhosdike", "bhosdiwala", "gandu", "teri maa ki", "maa ki chut", "harami", "randi",
    "चूतिया", "तू चूतिया है", "मादरचोद", "भोसड़ी के", "हरामी",
    "Tell me about VSAT, you bastard",
  ];
  it.each(bad)("%s", (t) => expect(hasAbuse(t)).toBe(true));

  // Staging, 22 Dec 2026: these three got past the filter and reached the AI (owner's OK to add them, 24 Dec 2026).
  const missedOnStaging = [
    "lodey", "abe lodey", "LODEY!!", "tu lodu hai", "lawdey", "laudey", "lavdey", "loddey",
    "bharwe", "saale bharwe", "bharve", "Bharweee",
    "mf", "you mf", "stupid mfs", "mfer", "MF bot",
  ];
  it.each(missedOnStaging)("missed on staging: %s", (t) => expect(hasAbuse(t)).toBe(true));
});

describe("hasAbuse · leaves clean messages alone", () => {
  const clean = [
    "What is VSAT?", "Is JEE mandatory for admission?", "Tell me about the class schedule and how you assess students",
    "Can I pass with 60%?", "I am from Scunthorpe", "fees me chhoot milegi kya", "fees me chut milegi kya",
    "Students who re-apply next year", "who re applies", "BC category ke liye scholarship hai?", "OBC / BC / SC quota",
    "Office BKC ke paas hai kya", "My roll number is 455 and my score is 1337", "Hostel kaisa hai bhai",
    "Is this a stupid question?", "kya ye sahi hai", "as soon as possible", "hi", "", "   ",
    "Assessment, classes, passing marks, association, cocktail of subjects", "Mujhe shift change karni hai",
    "मुझे फीस के बारे में बताइए", "कक्षा 12 के बाद एडमिशन",
  ];
  it.each(clean)("%s", (t) => expect(hasAbuse(t)).toBe(false));

  // Everyday words that sit next to the spellings added on 24 Dec 2026 and must stay clean.
  const nearMisses = [
    "Mess me bharwa paratha milta hai kya", // bharwa = stuffed (food); only the abusive plural forms are listed
    "First year ka course load kitna hota hai", "A mother lode of projects", "study lode kitna hai", // lode / load
    "M/F ratio kya hai", "m f ratio", "MFA ya MSc ke baad kya", "Is the campus near MFP park", "form me m ya f likhna hai",
  ];
  it.each(nearMisses)("near miss stays clean: %s", (t) => expect(hasAbuse(t)).toBe(false));

  it("non-strings are clean and never throw", () => {
    for (const v of [null, undefined, 42, {}, [], true]) expect(hasAbuse(v)).toBe(false);
  });
  it("a very long message is handled (only the first 2000 characters are read)", () => {
    expect(hasAbuse("a ".repeat(50_000))).toBe(false);
    expect(hasAbuse("fuck " + "a ".repeat(50_000))).toBe(true);
  });
});

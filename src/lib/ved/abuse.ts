/**
 * Ved chatbot · abusive-word filter. Runs on the server before anything else, so an abusive message never
 * reaches the AI and is never stored (the database keeps "[filtered]", migration 0268).
 *
 * How: the message is cut into words (lower case, look-alike signs → letters, see text.ts) and each word is
 * looked up in a Set. Also checked: the word with repeated letters squeezed ("fuuuck"), a run of single letters
 * joined ("f u c k"), and 2 or 3 neighbouring words joined, but those only against the short SPLIT list
 * ("mother fucker", "teri maa ki") — joining against every word would block "who re-applies" (who + re).
 * Whole words only, never "contains": "class", "assess", "Scunthorpe" and "chhoot" (discount) stay clean.
 *
 * Data structure: Set lookups, O(1) each → O(n) in the message length (n ≤ 500).
 *   Not used: one big regex of all words (O(n·k), hard to keep correct), Aho-Corasick (O(n) too, but it matches
 *   inside words, which is exactly the false positive we do not want).
 * Trade-off: a new spelling is missed until it is added to the list. Mild words ("stupid", "idiot") and words with
 *   an everyday meaning in admissions ("bc" = backward class, "chut" = discount, "bkc" = a place) are left out on
 *   purpose: a wrongly blocked student is worse than a missed mild word.
 *   Added on 24 Dec 2026 (missed on staging, owner's OK): "lodey", "bharwe", "mf" and their close spellings.
 *   Left out with them on purpose: "lode" (an English word and a common typo of "load") and "bharwa" / "bharva"
 *   (also the everyday word for "stuffed", as in bharwa paratha).
 */
import { squeeze, words } from "./text";

const ENGLISH = [
  "fuck", "fucks", "fucker", "fuckers", "fucked", "fucking", "fuckin", "fck", "fuk", "fuker", "motherfucker", "mofo",
  "mf", "mfs", "mfer", "mfers",
  "shit", "shits", "shitty", "bullshit", "bitch", "bitches", "bastard", "bastards", "asshole", "assholes", "arsehole",
  "dick", "dickhead", "cock", "cocksucker", "cunt", "cunts", "pussy", "slut", "sluts", "whore", "whores", "wanker", "twat",
  "jackass", "dumbass", "retard", "retarded", "nigger", "niggers", "nigga", "faggot", "faggots",
];

const HINGLISH = [
  "chutiya", "chutiye", "chutia", "chutiyapa", "chootiya", "chootiye", "chutya",
  "madarchod", "maderchod", "madarchot", "madrchod", "motherchod", "behenchod", "bhenchod", "behnchod", "benchod", "bhanchod",
  "bhosdike", "bhosdiwale", "bhosdi", "bhosda", "bhosadike", "bsdk", "bkl", "mkc", "tmkc",
  "gandu", "gaandu", "gaand", "gand", "lund", "lauda", "laude", "lawda", "lawde", "lavda", "lavde", "loda",
  "lodey", "lodu", "laudey", "lawdey", "lavdey",
  "randi", "raand", "randwa", "bhadwa", "bhadwe", "bhadve", "bhadva", "bharwe", "bharve", "harami", "haramzada", "haramzade", "haramkhor",
  "kamina", "kamine", "kutiya", "chinki", "jhaatu", "jhatu",
];

/** Matched only when 2 or 3 neighbouring words are joined: bad words people write with a space, and phrases. */
const SPLIT = [
  "motherfucker", "motherfuckers", "motherfucking", "asshole", "assholes", "dickhead", "bullshit", "cocksucker",
  "madarchod", "maderchod", "behenchod", "bhenchod", "behnchod", "benchod",
  "terimaaki", "terimaki", "maakichut", "makichut", "maachuda", "machuda", "maakabhosda", "behenkelaude", "behenkelode", "bhenkelode",
];

const DEVANAGARI = [
  "चूतिया", "चुतिया", "चूतिये", "चुतिये", "मादरचोद", "बहनचोद", "भेनचोद", "बहिनचोद", "भोसड़ी", "भोसडी", "भोसड़ीके", "भोसडीके",
  "गांडू", "गाँडू", "गांड", "गाँड", "लंड", "लौड़ा", "लौडा", "लौड़े", "लौडे", "रंडी", "भड़वा", "भडवा", "भड़वे", "भडवे",
  "हरामी", "हरामज़ादा", "हरामजादा", "हरामखोर", "कमीना", "कमीने", "कुतिया",
];

/** A word that only has to START with one of these (covers endings such as -s, -ing, -pan, -giri). */
const STEMS = ["fuck", "motherfuck", "madarchod", "maderchod", "bhenchod", "behenchod", "bhosd", "chutiy", "chootiy", "मादरचोद", "बहनचोद", "भोसड", "चूतिय", "चुतिय"]
  .map((w) => w.normalize("NFKC"));

const EXACT: ReadonlySet<string> = new Set([...ENGLISH, ...HINGLISH, ...DEVANAGARI].map((w) => w.normalize("NFKC")));
/** The same words with repeated letters squeezed; very short results are dropped so "as" or "hi" can never match. */
const SQUEEZED: ReadonlySet<string> = new Set([...EXACT].map(squeeze).filter((w) => w.length >= 4));
const JOINED: ReadonlySet<string> = new Set(SPLIT);

function bad(w: string): boolean {
  if (EXACT.has(w)) return true;
  const s = squeeze(w);
  if (s !== w && (SQUEEZED.has(s) || EXACT.has(s))) return true;
  for (const stem of STEMS) if (w.startsWith(stem) || s.startsWith(stem)) return true;
  return false;
}

/** True when the message has an abusive or derogatory word. O(n). Never throws; non-strings are clean. */
export function hasAbuse(text: unknown): boolean {
  if (typeof text !== "string" || !text) return false;
  const ws = words(text.slice(0, 2000), { lookAlikes: true });

  let singles = ""; // a run of one-letter words: "f u c k", "f.u.c.k"
  for (let i = 0; i < ws.length; i++) {
    const w = ws[i];
    if (bad(w)) return true;
    if (i + 1 < ws.length && JOINED.has(w + ws[i + 1])) return true;
    if (i + 2 < ws.length && JOINED.has(w + ws[i + 1] + ws[i + 2])) return true;
    if (w.length === 1) {
      singles += w;
      if (singles.length >= 3 && bad(singles)) return true;
    } else singles = "";
  }
  return false;
}

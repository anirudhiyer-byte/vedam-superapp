/**
 * Talk to a Counsellor · question step order (owner, 18 Dec 2026): question box first (phone users see "ask" first),
 * then the topic (required, so above the button), then the button, then Quick answers for the chosen topic.
 */
import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { QuestionForm } from "./talk-to-counsellor";

(globalThis as unknown as { React: typeof React }).React = React;
const noop = () => undefined;
const html = (topic: "fees" | null) =>
  renderToStaticMarkup(React.createElement(QuestionForm, {
    question: "", onQuestion: noop, topic, onTopic: noop, left: 500, error: null, busy: false, onSubmit: noop,
  }));

describe("QuestionForm order", () => {
  it("question box → topic chips → button → Quick answers", () => {
    const h = html("fees");
    const at = (needle: string) => { const i = h.indexOf(needle); expect(i, needle).toBeGreaterThanOrEqual(0); return i; };
    const textarea = at("<textarea");
    const topics = at('role="radiogroup"');
    const button = at(">Request a call back</button>");
    const faqs = at("Quick answers");
    expect(textarea).toBeLessThan(topics);
    expect(topics).toBeLessThan(button);
    expect(button).toBeLessThan(faqs);
  });
  it("Quick answers point up to the form, and only show once a topic is chosen", () => {
    expect(html("fees")).toContain("Still have a question? Ask a counsellor above.");
    expect(html(null)).not.toContain("Quick answers");
  });
});

import { describe, expect, it } from "vitest";
import { EMAIL_VIEW_SANDBOX, emailHtmlForViewer } from "./view-html";

describe("emailHtmlForViewer", () => {
  it("puts the base tag inside <head>", () => {
    expect(emailHtmlForViewer('<!DOCTYPE html><html><head lang="en"><title>x</title></head><body>a</body></html>'))
      .toBe('<!DOCTYPE html><html><head lang="en"><base target="_blank"><title>x</title></head><body>a</body></html>');
  });

  it("keeps the doctype first when there is no <head>", () => {
    expect(emailHtmlForViewer("<!doctype html><p>hi</p>")).toBe('<!doctype html><base target="_blank"><p>hi</p>');
  });

  it("prepends for a plain fragment", () => {
    expect(emailHtmlForViewer('<p><a href="https://vedam.org">x</a></p>')).toBe('<base target="_blank"><p><a href="https://vedam.org">x</a></p>');
  });

  it("does not mistake <header> for <head>", () => {
    expect(emailHtmlForViewer("<header>h</header>")).toBe('<base target="_blank"><header>h</header>');
  });
});

describe("EMAIL_VIEW_SANDBOX", () => {
  it("never allows scripts, forms, same-origin or top navigation", () => {
    for (const bad of ["allow-scripts", "allow-same-origin", "allow-forms", "allow-top-navigation"]) {
      expect(EMAIL_VIEW_SANDBOX.split(" ")).not.toContain(bad);
    }
  });
});

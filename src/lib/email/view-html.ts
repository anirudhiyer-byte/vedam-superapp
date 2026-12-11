/**
 * Saved email HTML is shown in a sandboxed iframe (scripts never run).
 * This adds <base target="_blank"> so links in the email open in a new tab
 * instead of inside the small preview box. It goes inside <head> when there is one,
 * so a leading <!doctype> stays first and the email keeps its layout.
 */
const BASE = '<base target="_blank">';

export function emailHtmlForViewer(html: string): string {
  const head = /<head(\s[^>]*)?>/i.exec(html);
  if (head) {
    const at = head.index + head[0].length;
    return html.slice(0, at) + BASE + html.slice(at);
  }
  const doctype = /^\s*<!doctype[^>]*>/i.exec(html);
  if (doctype) {
    const at = doctype[0].length;
    return html.slice(0, at) + BASE + html.slice(at);
  }
  return BASE + html;
}

/** Sandbox for the email viewer: no scripts, no forms, no top navigation; only links may open a new tab. */
export const EMAIL_VIEW_SANDBOX = "allow-popups allow-popups-to-escape-sandbox";

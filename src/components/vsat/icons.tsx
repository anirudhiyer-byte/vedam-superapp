/**
 * Line icons for the applicant (VSAT) pages — used instead of emojis so the UI renders the same on
 * every device and takes the theme colour (`currentColor`).
 * 24 × 24 grid, round caps and joins, 1.8 stroke. Decorative by default (aria-hidden); give the
 * parent control the accessible name.
 */
import type { ReactNode, SVGProps } from "react";

type IconProps = Omit<SVGProps<SVGSVGElement>, "children"> & { size?: number };

function make(name: string, paths: ReactNode) {
  function Icon({ size = 18, strokeWidth = 1.8, className, ...rest }: IconProps) {
    return (
      <svg
        xmlns="http://www.w3.org/2000/svg" width={size} height={size} viewBox="0 0 24 24" fill="none"
        stroke="currentColor" strokeWidth={strokeWidth} strokeLinecap="round" strokeLinejoin="round"
        aria-hidden="true" focusable="false" className={className ? `shrink-0 ${className}` : "shrink-0"} {...rest}
      >
        {paths}
      </svg>
    );
  }
  Icon.displayName = `Icon${name}`;
  return Icon;
}

/* navigation */
export const ArrowRight = make("ArrowRight", <><path d="M5 12h14" /><path d="m13 6 6 6-6 6" /></>);
export const ArrowLeft = make("ArrowLeft", <><path d="M19 12H5" /><path d="m11 18-6-6 6-6" /></>);
export const ChevronRight = make("ChevronRight", <path d="m9 6 6 6-6 6" />);
export const ChevronDown = make("ChevronDown", <path d="m6 9 6 6 6-6" />);
export const ChevronUp = make("ChevronUp", <path d="m18 15-6-6-6 6" />);
export const ExternalLink = make("ExternalLink", <><path d="M14 4h6v6" /><path d="M20 4 11 13" /><path d="M19 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1h5" /></>);
export const Close = make("Close", <><path d="M6 6l12 12" /><path d="M18 6 6 18" /></>);

/* status */
export const Check = make("Check", <path d="m5 12.5 4.5 4.5L19 7.5" />);
export const CheckCircle = make("CheckCircle", <><circle cx="12" cy="12" r="9" /><path d="m8.2 12.3 2.6 2.6 5-5.2" /></>);
export const Lock = make("Lock", <><rect x="5" y="10.5" width="14" height="10" rx="2.2" /><path d="M8.5 10.5V7.8a3.5 3.5 0 0 1 7 0v2.7" /></>);
export const Info = make("Info", <><circle cx="12" cy="12" r="9" /><path d="M12 11v5" /><path d="M12 7.6h.01" /></>);
export const AlertCircle = make("AlertCircle", <><circle cx="12" cy="12" r="9" /><path d="M12 7.5v5" /><path d="M12 16.2h.01" /></>);
export const Sparkles = make("Sparkles", <><path d="M12 3.5l1.7 4.6 4.6 1.7-4.6 1.7L12 16.1l-1.7-4.6L5.7 9.8l4.6-1.7z" /><path d="M18.5 15.5l.7 1.8 1.8.7-1.8.7-.7 1.8-.7-1.8-1.8-.7 1.8-.7z" /></>);

/* time */
export const Calendar = make("Calendar", <><rect x="3.5" y="5" width="17" height="15.5" rx="2.4" /><path d="M3.5 10h17" /><path d="M8 3v4" /><path d="M16 3v4" /></>);
export const Hourglass = make("Hourglass", <><path d="M6.5 3.5h11" /><path d="M6.5 20.5h11" /><path d="M7.5 3.5c0 4.5 4.5 5.5 4.5 8.5s-4.5 4-4.5 8.5" /><path d="M16.5 3.5c0 4.5-4.5 5.5-4.5 8.5s4.5 4 4.5 8.5" /></>);
export const Timer = make("Timer", <><circle cx="12" cy="13.5" r="7.5" /><path d="M12 13.5V10" /><path d="M9.5 2.5h5" /><path d="m18.5 6.5 1.5-1.5" /></>);

/* things */
export const Mail = make("Mail", <><rect x="3" y="5.5" width="18" height="13" rx="2.2" /><path d="m3.6 7 8.4 6 8.4-6" /></>);
export const MailCheck = make("MailCheck", <><path d="M21 12.5V7.7a2.2 2.2 0 0 0-2.2-2.2H5.2A2.2 2.2 0 0 0 3 7.7v8.6a2.2 2.2 0 0 0 2.2 2.2H13" /><path d="m3.6 7 8.4 6 8.4-6" /><path d="m16 18 2 2 4-4" /></>);
export const MessageCircle = make("MessageCircle", <path d="M20.5 11.7a8.3 8.3 0 0 1-12.2 7.3L3.5 20.5l1.6-4.6A8.3 8.3 0 1 1 20.5 11.7z" />);
export const Phone = make("Phone", <path d="M5 3.5h3.3l1.6 4.2-2.1 1.3a11 11 0 0 0 5.2 5.2l1.3-2.1 4.2 1.6V17a2.2 2.2 0 0 1-2.2 2.2A15.7 15.7 0 0 1 2.8 5.7 2.2 2.2 0 0 1 5 3.5z" />);
export const Receipt = make("Receipt", <><path d="M5.5 3h13v18l-2.2-1.5L14.1 21l-2.1-1.5L9.9 21l-2.2-1.5L5.5 21z" /><path d="M9 8h6" /><path d="M9 12h6" /><path d="M9 16h3.5" /></>);
export const BookOpen = make("BookOpen", <><path d="M2.5 5.5c3-1.3 6.3-1.3 9.5.6v13.4c-3.2-1.9-6.5-1.9-9.5-.6z" /><path d="M21.5 5.5c-3-1.3-6.3-1.3-9.5.6v13.4c3.2-1.9 6.5-1.9 9.5-.6z" /></>);
export const FileText = make("FileText", <><path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z" /><path d="M14 3v5h5" /><path d="M9 13h6" /><path d="M9 17h6" /></>);
export const Books = make("Books", <><rect x="3.5" y="4" width="4.5" height="16" rx="1" /><rect x="8" y="4" width="4.5" height="16" rx="1" /><path d="m13.6 5.2 4.3-1.1 3.6 14.4-4.3 1.1z" /></>);
export const ClipboardPen = make("ClipboardPen", <><path d="M9 3.5h6v3H9z" /><path d="M15 5h2.5A1.5 1.5 0 0 1 19 6.5v4" /><path d="M9 5H6.5A1.5 1.5 0 0 0 5 6.5v13A1.5 1.5 0 0 0 6.5 21h5" /><path d="m15.5 20.5-2.5.5.5-2.5 5.3-5.3a1.4 1.4 0 0 1 2 2z" /></>);
export const Award = make("Award", <><circle cx="12" cy="9" r="5.5" /><path d="M8.6 13.4 7.5 21l4.5-2.5 4.5 2.5-1.1-7.6" /></>);
export const Target = make("Target", <><circle cx="12" cy="12" r="8.5" /><circle cx="12" cy="12" r="5" /><circle cx="12" cy="12" r="1.5" /></>);
export const Users = make("Users", <><circle cx="9" cy="8.5" r="3.5" /><path d="M2.5 20a6.5 6.5 0 0 1 13 0" /><path d="M16 5.2a3.5 3.5 0 0 1 0 6.6" /><path d="M18.5 14.2A6.5 6.5 0 0 1 21.5 20" /></>);
export const GraduationCap = make("GraduationCap", <><path d="M2.5 9 12 4.5 21.5 9 12 13.5z" /><path d="M6.5 11v4.5c0 1.6 2.5 3 5.5 3s5.5-1.4 5.5-3V11" /><path d="M21.5 9v5" /></>);
export const Zap = make("Zap", <path d="M13 2.5 4.5 13.5H12l-1 8 8.5-11H12z" />);
export const Plus = make("Plus", <><path d="M12 5v14" /><path d="M5 12h14" /></>);
export const Upload = make("Upload", <><path d="M12 15V4" /><path d="m7 8.5 5-5 5 5" /><path d="M4.5 15v3.5A2 2 0 0 0 6.5 20.5h11a2 2 0 0 0 2-2V15" /></>);
export const Ticket = make("Ticket", <><path d="M3.5 7.5A1.5 1.5 0 0 1 5 6h14a1.5 1.5 0 0 1 1.5 1.5V10a2 2 0 0 0 0 4v2.5A1.5 1.5 0 0 1 19 18H5a1.5 1.5 0 0 1-1.5-1.5V14a2 2 0 0 0 0-4z" /><path d="M14.5 6v12" strokeDasharray="2 2.2" /></>);
export const Seat = make("Seat", <><path d="M6.5 11V6.5a2.5 2.5 0 0 1 2.5-2.5h6a2.5 2.5 0 0 1 2.5 2.5V11" /><rect x="4" y="11" width="16" height="5.5" rx="2" /><path d="M6.5 16.5V20" /><path d="M17.5 16.5V20" /></>);
export const Laptop = make("Laptop", <><rect x="4" y="5" width="16" height="11" rx="1.8" /><path d="M2.5 19h19" /></>);
export const Wifi = make("Wifi", <><path d="M2.5 9a14 14 0 0 1 19 0" /><path d="M5.5 12.5a9.5 9.5 0 0 1 13 0" /><path d="M8.8 15.9a4.8 4.8 0 0 1 6.4 0" /><path d="M12 19.2h.01" /></>);
export const TrendingUp = make("TrendingUp", <><path d="M4 17l6-6 4 4 6-7" /><path d="M15 8h5v5" /></>);
export const Trophy = make("Trophy",<><path d="M7.5 4h9v5a4.5 4.5 0 0 1-9 0z" /><path d="M7.5 6H4.5a3 3 0 0 0 3 4.2" /><path d="M16.5 6h3a3 3 0 0 1-3 4.2" /><path d="M12 13.5V17" /><path d="M8.5 20.5h7l-.8-3.5H9.3z" /></>);

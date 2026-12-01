import { describe, expect, it } from "vitest";
import { firstMissingKey, formSubmitted } from "./form-missing";

describe("formSubmitted", () => {
  it("completed form_status or the _meta.submitted flag counts", () => {
    expect(formSubmitted({ form_status: "completed" })).toBe(true);
    expect(formSubmitted({ form_status: "completed", form_data: null })).toBe(true);
    expect(formSubmitted({ form_status: "in_progress", form_data: { _meta: { submitted: true } } })).toBe(true);
    expect(formSubmitted({ form_status: null, form_data: { basic: { name: "x" }, _meta: { completed: ["basic"], submitted: true } } })).toBe(true);
  });
  it("anything else is not submitted", () => {
    expect(formSubmitted({})).toBe(false);
    expect(formSubmitted({ form_status: null, form_data: null })).toBe(false);
    expect(formSubmitted({ form_status: "in_progress", form_data: { _meta: { completed: ["basic"], submitted: false } } })).toBe(false);
    expect(formSubmitted({ form_status: "in_progress", form_data: { _meta: { submitted: "true" } } })).toBe(false);
    expect(formSubmitted({ form_status: "not_started", form_data: "oops" })).toBe(false);
  });
});

const order = ["full_name", "dob", "gender", "school", "parent_name", "parent_phone"];

describe("firstMissingKey", () => {
  it("nothing missing → null", () => {
    expect(firstMissingKey(order, [])).toBeNull();
  });
  it("picks the first missing question in the form's order, not the server's", () => {
    expect(firstMissingKey(order, ["parent_phone", "gender"])).toBe("gender");
    expect(firstMissingKey(order, ["school"])).toBe("school");
  });
  it("ignores keys that aren't on this section", () => {
    expect(firstMissingKey(order, ["not_here", "parent_name"])).toBe("parent_name");
    expect(firstMissingKey(order, ["not_here"])).toBeNull();
  });
});

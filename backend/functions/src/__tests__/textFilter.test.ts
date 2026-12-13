import { test } from "node:test";
import assert from "node:assert";
import { textViolation } from "../textFilter";

test("allows normal chat", () => {
  for (const t of ["هلا شلونك", "عمري 25 سنة", "شفت فلم كسرى؟", "اسمي زبيدة", "ok see you at 9"]) assert.equal(textViolation(t), null, t);
});
test("hides contacts, links and sexual words", () => {
  for (const t of ["رقمي 0770 123 4567", "٠٧٧٠١٢٣٤٥٦٧", "www.site.com", "t.me/abc", "ضيفني سناب: ali_99", "@ali_99", "تحب سكس؟", "send nudes"]) assert.notEqual(textViolation(t), null, t);
});

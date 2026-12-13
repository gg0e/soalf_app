import { test } from "node:test";
import assert from "node:assert";
import { validateName } from "../names";

test("accepts normal names", () => {
  for (const n of ["نجمة الليل", "Ali_99", "سما"]) assert.equal(validateName(n), null, n);
});
test("rejects bad names", () => {
  for (const n of ["ab", "علي Ali", "س ك س", "ادمـــن", "07701234567", "x".repeat(21), "<script>"]) assert.notEqual(validateName(n), null, n);
});

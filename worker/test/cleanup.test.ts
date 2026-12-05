import assert from "node:assert/strict";
import test from "node:test";
import { cleanDay, creditDay, joinRuns, type RawInterval } from "../src/merge.ts";

function row(deviceId: string, startMs: number, endMs: number, inputMs = startMs, appKey = "A"): RawInterval {
  return { deviceId, appKey, startMs, endMs, inputMs };
}

function credit(rows: RawInterval[]) {
  return creditDay(rows, 0, 100_000);
}

test("touching and overlapping pieces of one computer and app become one run with the latest input", () => {
  const runs = joinRuns([row("a", 0, 100, 90), row("a", 100, 200, 150), row("a", 150, 250, 120), row("a", 300, 400, 310)]);
  assert.deepEqual(runs, [row("a", 0, 250, 150), row("a", 300, 400, 310)]);
});

test("other computers and other apps are not joined", () => {
  const runs = joinRuns([row("a", 0, 100), row("b", 100, 200), row("a", 100, 200, 100, "B")]);
  assert.equal(runs.length, 3);
});

test("joining keeps the result when nothing else overlaps", () => {
  const pieces = [row("a", 0, 100, 90), row("a", 100, 200, 150), row("b", 500, 600, 550)];
  const runs = cleanDay(pieces, []);
  assert.equal(runs.length, 2);
  assert.deepEqual(credit(runs), credit(pieces));
});

test("a join that would change the winner falls back to unjoined runs", () => {
  // b overlaps the second piece of a. Joined, a's run carries the latest input 100 and takes the overlap from b.
  const pieces = [row("a", 0, 100, 100), row("a", 100, 200, 10)];
  const others = [row("b", 120, 180, 90)];
  const joined = joinRuns(pieces);
  assert.notDeepEqual(credit([...joined, ...others]), credit([...pieces, ...others]));
  const runs = cleanDay(pieces, others);
  assert.equal(runs.length, 2);
  assert.deepEqual(credit([...runs, ...others]), credit([...pieces, ...others]));
});

test("cleaned random days give the same credit", () => {
  let seed = 7;
  const next = (n: number) => {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    return seed % n;
  };
  for (let round = 0; round < 200; round += 1) {
    const pieces: RawInterval[] = [];
    const others: RawInterval[] = [];
    for (let index = 0; index < 12; index += 1) {
      const start = next(900);
      const end = start + 1 + next(120);
      const made = row(["a", "b", "c"][next(3)], start, end, start + next(end - start), ["A", "B"][next(2)]);
      (next(4) === 0 ? others : pieces).push(made);
    }
    const runs = cleanDay(pieces, others);
    assert.deepEqual(credit([...runs, ...others]), credit([...pieces, ...others]));
  }
});

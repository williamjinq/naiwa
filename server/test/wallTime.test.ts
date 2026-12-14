import assert from 'node:assert/strict';
import { test } from 'node:test';
import { nextSlot } from '../src/wallTime.js';

test('schedules a Friday afternoon in the user timezone', () => {
  const now = new Date('2026-12-14T00:00:00Z');
  assert.equal(nextSlot('周五 17:30', 10080, 'Asia/Shanghai', now), '2026-12-18T09:30:00.000Z');
});
test('retains the wall clock across a DST change', () => {
  const now = new Date('2026-03-06T22:30:01Z');
  assert.equal(nextSlot('周五 17:30', 10080, 'America/New_York', now), '2026-03-13T21:30:00.000Z');
});
test('respects a normal interval without wall time', () => {
  const now = new Date('2026-12-14T00:00:00Z');
  assert.equal(nextSlot('every 10 minutes', 10, 'Asia/Shanghai', now), '2026-12-14T00:10:00.000Z');
});

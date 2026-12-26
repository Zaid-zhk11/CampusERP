import { describe, expect, it } from 'vitest';
import {
  displayName,
  formatDate,
  formatDateTime,
  formatMoney,
  formatNumber,
  formatPercent,
  formatTime,
  humanise,
  initials,
  titleCase,
  truncate,
} from '@/lib/format';

/**
 * The presentation helpers render every date, amount and status code on every
 * screen, but no suite exercised them. These pin the exact strings the UI
 * shows — including the en-IN grouping and the `—` placeholder rules — so a
 * formatting change is a deliberate, reviewed change rather than drift.
 */

// A local (not UTC) instant, so the expected day never depends on the runner's timezone.
const AT = new Date(2026, 7, 15, 9, 5);

describe('formatDate / formatDateTime / formatTime', () => {
  it('formats a date as 15 Aug 2026', () => {
    expect(formatDate(AT)).toBe('15 Aug 2026');
    expect(formatDate('2026-08-15T12:00:00')).toBe('15 Aug 2026');
    expect(formatDateTime(AT)).toBe('15 Aug 2026, 09:05');
    expect(formatTime(AT)).toBe('09:05');
  });

  it('shows an em dash for empty values', () => {
    for (const empty of [null, undefined, '']) {
      expect(formatDate(empty)).toBe('—');
      expect(formatDateTime(empty)).toBe('—');
      expect(formatTime(empty)).toBe('—');
    }
  });

  it('returns an unparseable value unchanged instead of "Invalid Date"', () => {
    expect(formatDate('not-a-date')).toBe('not-a-date');
    expect(formatDateTime('not-a-date')).toBe('not-a-date');
    expect(formatTime('not-a-date')).toBe('not-a-date');
  });
});

describe('formatMoney / formatNumber / formatPercent', () => {
  it('formats money in INR with Indian digit grouping', () => {
    expect(formatMoney(1000)).toBe('₹1,000.00');
    expect(formatMoney(1234567.5)).toBe('₹12,34,567.50');
    expect(formatMoney('2500.5')).toBe('₹2,500.50');
    expect(formatMoney(0)).toBe('₹0.00');
  });

  it('formats plain numbers with Indian grouping', () => {
    expect(formatNumber(1000000)).toBe('10,00,000');
    expect(formatNumber('1234.567')).toBe('1,234.567');
    expect(formatNumber(0)).toBe('0');
  });

  it('formats percents to one decimal place', () => {
    expect(formatPercent(85)).toBe('85.0%');
    expect(formatPercent('12.34')).toBe('12.3%');
    expect(formatPercent(0)).toBe('0.0%');
  });

  it('shows an em dash for empty values and passes non-numbers through', () => {
    for (const format of [formatMoney, formatNumber, formatPercent]) {
      expect(format(null)).toBe('—');
      expect(format(undefined)).toBe('—');
      expect(format('')).toBe('—');
      expect(format('abc')).toBe('abc');
      expect(format(Number.NaN)).toBe('NaN');
    }
  });
});

describe('humanise / titleCase', () => {
  it('turns status codes into sentence case', () => {
    expect(humanise('SOME_STATUS_CODE')).toBe('Some status code');
    expect(humanise('hall-ticket_required')).toBe('Hall ticket required');
    expect(humanise('PAID')).toBe('Paid');
  });

  it('turns status codes into title case', () => {
    expect(titleCase('some-status-code')).toBe('Some Status Code');
    expect(titleCase('ACADEMIC_YEAR')).toBe('Academic Year');
  });

  it('shows an em dash for empty values', () => {
    expect(humanise(null)).toBe('—');
    expect(humanise('')).toBe('—');
    expect(titleCase(undefined)).toBe('—');
    expect(titleCase('')).toBe('—');
  });
});

describe('truncate', () => {
  it('leaves text at or under the limit alone', () => {
    expect(truncate('short')).toBe('short');
    expect(truncate('12345', 5)).toBe('12345');
  });

  it('cuts over-long text to the limit, ending in an ellipsis', () => {
    expect(truncate('hello world', 5)).toBe('hell…');
    const long = truncate('a'.repeat(81));
    expect(long).toHaveLength(80);
    expect(long.endsWith('…')).toBe(true);
  });

  it('shows an em dash for empty values', () => {
    expect(truncate(null)).toBe('—');
    expect(truncate('')).toBe('—');
  });
});

describe('initials', () => {
  it('takes the first letters of the first and last names', () => {
    expect(initials('Meera Sharma')).toBe('MS');
    expect(initials('Meera K Sharma')).toBe('MS');
    expect(initials('  asha   rao ')).toBe('AR');
  });

  it('takes two letters from a single name', () => {
    expect(initials('Meera')).toBe('ME');
    expect(initials('A')).toBe('A');
  });

  it('falls back to "?" when there is no name', () => {
    expect(initials(null)).toBe('?');
    expect(initials(undefined)).toBe('?');
    expect(initials('')).toBe('?');
    expect(initials('   ')).toBe('?');
  });
});

describe('displayName', () => {
  it('turns an email-style username into a person name', () => {
    expect(displayName('asha.rao@college.edu')).toBe('Asha Rao');
    expect(displayName('asha_rao-kumar@college.edu')).toBe('Asha Rao Kumar');
    expect(displayName('a.b@college.edu')).toBe('A B');
  });

  it('leaves a plain username as it is', () => {
    expect(displayName('principal')).toBe('principal');
  });

  it('only capitalises the first character of each part', () => {
    expect(displayName('ASHA.RAO@college.edu')).toBe('ASHA RAO');
  });
});

import { describe, expect, it } from 'vitest';
import { can, canAny, canReadModule, parseContext, type SimsContext } from '@/lib/context';
import { staffSection, STAFF_SECTIONS } from '@/lib/staff-sections';
import { cn } from '@/lib/utils';
import { distinctValues, filterByQuery, labelFor, matchesQuery } from '@/features/shared/filter';
import { label, type LabelMaps } from '@/features/shared/lookup-labels';

/**
 * The small shared helpers the list screens and the sidebar lean on.
 * `filterByQuery` decides which rows a search box shows, the permission
 * predicates decide which screens a user may open, and `label`/`labelFor`
 * decide what a foreign key reads as — none of them had direct tests.
 */

describe('matchesQuery / filterByQuery', () => {
  const rows = [
    { name: 'Alice Sharma', room: 'A-101', fees: 4200 },
    { name: 'Bob Verma', room: 'B-202', fees: 1500 },
    { name: null, room: 'C-303', fees: 900 },
  ];

  it('matches case-insensitively across cells, including numbers', () => {
    expect(matchesQuery(['Alice Sharma', 42], 'alice')).toBe(true);
    expect(matchesQuery(['Alice Sharma'], 'SHARMA')).toBe(true);
    expect(matchesQuery([4200], '420')).toBe(true);
    expect(matchesQuery(['B-202'], ' b-202 ')).toBe(true);
  });

  it('matches inside nested cell arrays and never matches null cells', () => {
    expect(matchesQuery([['a', 'B']], 'b')).toBe(true);
    expect(matchesQuery([null, undefined], 'x')).toBe(false);
    expect(matchesQuery(['Alice'], 'zebra')).toBe(false);
  });

  it('treats a blank query as "keep everything"', () => {
    expect(matchesQuery(['anything'], '')).toBe(true);
    expect(matchesQuery(['anything'], '   ')).toBe(true);
    const all = filterByQuery(rows, '  ', (r) => [r.name, r.room]);
    expect(all).toEqual(rows);
    expect(all).not.toBe(rows); // a copy, so callers may sort it freely
  });

  it('keeps only the rows whose cells match', () => {
    expect(filterByQuery(rows, 'sharma', (r) => [r.name, r.room])).toEqual([rows[0]]);
    expect(filterByQuery(rows, '303', (r) => [r.name, r.room]).map((r) => r.room)).toEqual(['C-303']);
    expect(filterByQuery(rows, 'nobody', (r) => [r.name])).toEqual([]);
  });
});

describe('labelFor / distinctValues', () => {
  const options = [
    { id: 1, label: 'Main campus' },
    { id: 2, label: 'North campus' },
  ];

  it('resolves a foreign key to its label, falling back to the raw id', () => {
    expect(labelFor(options, 2)).toBe('North campus');
    expect(labelFor(options, 99)).toBe('#99');
    expect(labelFor(options, 0)).toBe('#0');
    expect(labelFor(options, null)).toBe('—');
    expect(labelFor(options, undefined)).toBe('—');
  });

  it('collects distinct non-empty values, sorted', () => {
    const rows = [{ v: 'B' }, { v: 'a' }, { v: 'B' }, { v: '' }, { v: null }, { v: undefined }, { v: 'C' }];
    expect(distinctValues(rows, (r) => r.v)).toEqual(['a', 'B', 'C']);
    expect(distinctValues([], (r: { v: string }) => r.v)).toEqual([]);
  });
});

describe('label (lookup maps)', () => {
  const maps: LabelMaps = { campus: new Map([[1, 'Main campus']]) };

  it('reads the label for a table and id', () => {
    expect(label(maps, 'campus', 1)).toBe('Main campus');
  });

  it('falls back to the number when the name is not visible', () => {
    expect(label(maps, 'campus', 9)).toBe('#9'); // unknown id
    expect(label(maps, 'department', 1)).toBe('#1'); // table never loaded
    expect(label(maps, 'campus', null)).toBe('—');
    expect(label(maps, 'campus', undefined)).toBe('—');
  });
});

describe('cn', () => {
  it('joins class names and drops falsy ones', () => {
    expect(cn('text-sm', 'font-bold')).toBe('text-sm font-bold');
    expect(cn('text-sm', false, undefined, null)).toBe('text-sm');
    expect(cn()).toBe('');
  });

  it('lets a later conflicting Tailwind class win', () => {
    expect(cn('px-2', 'px-4')).toBe('px-4');
  });
});

describe('permission predicates', () => {
  const ctx: SimsContext = {
    user_id: 1,
    username: 'u',
    email: null,
    student_id: null,
    employee_id: null,
    mfa_setup_required: false,
    roles: [],
    readable_modules: ['STUDENT', 'FEES'],
    permissions: ['STUDENT.READ', 'FEES.READ'],
  };

  it('can() is an exact match only', () => {
    expect(can(ctx, 'STUDENT.READ')).toBe(true);
    expect(can(ctx, 'student.read')).toBe(false);
    expect(can(ctx, 'STUDENT')).toBe(false);
    expect(can(ctx, 'STUDENT.WRITE')).toBe(false);
  });

  it('canAny() needs one of the codes, and false when none are given', () => {
    expect(canAny(ctx, 'STUDENT.WRITE', 'FEES.READ')).toBe(true);
    expect(canAny(ctx, 'STUDENT.WRITE', 'IAM.ADMIN')).toBe(false);
    expect(canAny(ctx)).toBe(false);
  });

  it('canReadModule() checks the readable module list', () => {
    expect(canReadModule(ctx, 'FEES')).toBe(true);
    expect(canReadModule(ctx, 'REPORTING')).toBe(false);
  });
});

describe('parseContext hardening', () => {
  it('rejects non-objects and payloads without a numeric user_id', () => {
    for (const bad of [null, undefined, 'user', 42, [], {}, { user_id: '1' }, { user_id: null }]) {
      expect(parseContext(bad)).toBeNull();
    }
  });

  it('fills safe defaults for a minimal payload', () => {
    expect(parseContext({ user_id: 7 })).toEqual({
      user_id: 7,
      username: '',
      email: null,
      student_id: null,
      employee_id: null,
      mfa_setup_required: false,
      roles: [],
      readable_modules: [],
      permissions: [],
    });
  });

  it('keeps only strictly-typed values', () => {
    const ctx = parseContext({
      user_id: 7,
      username: 42,
      email: 123,
      student_id: '5', // a string id is not trusted
      employee_id: 9,
      mfa_setup_required: 1, // only the boolean true counts
      roles: 'not-an-array',
      readable_modules: [1, 'FEES'],
      permissions: [true, 'FEES.READ'],
    })!;
    expect(ctx.username).toBe('42');
    expect(ctx.email).toBeNull();
    expect(ctx.student_id).toBeNull();
    expect(ctx.employee_id).toBe(9);
    expect(ctx.mfa_setup_required).toBe(false);
    expect(ctx.roles).toEqual([]);
    expect(ctx.readable_modules).toEqual(['1', 'FEES']);
    expect(ctx.permissions).toEqual(['true', 'FEES.READ']);
  });

  it('coerces role rows, defaulting missing fields', () => {
    const ctx = parseContext({
      user_id: 7,
      roles: [{ role_code: 'REGISTRAR', scope_type: 'GLOBAL', campus_id: 'x' }],
      mfa_setup_required: true,
    })!;
    expect(ctx.mfa_setup_required).toBe(true);
    expect(ctx.roles).toEqual([
      {
        role_code: 'REGISTRAR',
        role_name: '',
        scope_type: 'GLOBAL',
        institution_id: null,
        campus_id: null,
        department_id: null,
        programme_id: null,
      },
    ]);
  });
});

describe('staffSection', () => {
  it('finds a section by its slug', () => {
    expect(staffSection('publication')).toMatchObject({ module: '21', group: 'PUBLICATION' });
    expect(staffSection('no-such-section')).toBeUndefined();
    expect(staffSection('')).toBeUndefined();
  });

  it('covers schema modules 20 to 34 exactly once, in order', () => {
    expect(STAFF_SECTIONS.map((s) => Number(s.module))).toEqual(
      Array.from({ length: 15 }, (_, i) => 20 + i),
    );
    expect(new Set(STAFF_SECTIONS.map((s) => s.slug)).size).toBe(STAFF_SECTIONS.length);
  });

  it('shares the RESEARCH group between modules 25 and 26, and leaves evidence unfiltered', () => {
    // Documented in staff-sections.ts: the screen's own dropdown is the finer instrument.
    expect(staffSection('research')?.group).toBe('RESEARCH');
    expect(staffSection('funded-research')?.group).toBe('RESEARCH');
    expect(staffSection('evidence')?.group).toBe('');
    expect(staffSection('evidence-requirements')?.group).toBe('');
    expect(staffSection('activity')?.group).toBe('');
  });
});

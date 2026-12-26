import { describe, expect, it } from 'vitest';
import {
  branchOf,
  childrenOf,
  DEFAULT_BRANCH,
  firstPk,
  inheritForeignKeys,
  ROOT_LABEL,
  ROOT_TABLE,
  rowDetail,
  rowLabel,
  stepFor,
  STRUCTURE_BRANCHES,
  STRUCTURE_STEPS,
  tablesIn,
  trimPathToBranch,
  type PathNode,
} from '@/features/structure/hierarchy';

/**
 * The institution-structure builder walks two flows (educational and civil)
 * over one set of foreign keys. Which buttons it offers, which path survives
 * a flow switch, and which foreign keys it hides from the form are all decided
 * here — wrong answers offer a button the database then refuses, or hide a
 * field the user still owes. These tests pin the edges to the DDL in
 * migrations 001 and 068, as the module header promises.
 */

const node = (table: string, key: number, row: Record<string, unknown> = {}): PathNode => ({
  table,
  key,
  label: table,
  row,
});

const institution = node('institution', 1, { institution_id: 1 });
const campus = node('campus', 2, { institution_id: 1, campus_id: 2 });
const department = node('department', 3, { campus_id: 2, department_id: 3 });
const programme = node('programme', 4, { department_id: 3, programme_id: 4 });
const land = node('land', 9, { campus_id: 2, land_id: 9 });
const building = node('building', 20, { campus_id: 2, land_id: 9, building_id: 20 });
const floor = node('floor', 30, { building_id: 20, floor_id: 30 });

describe('branch catalogue', () => {
  it('has exactly the educational and civil flows, educational first', () => {
    expect(STRUCTURE_BRANCHES.map((b) => b.id)).toEqual(['educational', 'civil']);
    expect(DEFAULT_BRANCH).toBe('educational');
    expect(ROOT_TABLE).toBe('institution');
    expect(ROOT_LABEL).toBe('Institutions');
  });

  it('branchOf resolves a branch and falls back to the first flow', () => {
    expect(branchOf('civil').label).toBe('Civil & property');
    expect(branchOf('educational').steps).toHaveLength(4);
    expect(branchOf('bogus' as never).id).toBe('educational');
  });

  it('unions both flows\u2019 steps (the shared campus edge appears once per flow)', () => {
    expect(STRUCTURE_STEPS).toHaveLength(9);
    expect(STRUCTURE_STEPS.filter((s) => s.table === 'campus')).toHaveLength(2);
  });
});

describe('childrenOf / stepFor / firstPk', () => {
  it('offers each table\u2019s children in its own flow only', () => {
    expect(childrenOf('institution', 'educational')).toEqual(['campus']);
    expect(childrenOf('campus', 'educational')).toEqual(['department']);
    expect(childrenOf('department', 'educational')).toEqual(['programme']);
    expect(childrenOf('programme', 'educational')).toEqual(['programme_specialization']);
    expect(childrenOf('programme_specialization', 'educational')).toEqual([]);
    // The civil tables are not offered while walking the educational flow.
    expect(childrenOf('campus', 'educational')).not.toContain('land');
    expect(childrenOf('building', 'educational')).toEqual([]);
  });

  it('offers the civil descent from the campus down', () => {
    expect(childrenOf('campus', 'civil')).toEqual(['land', 'building']);
    expect(childrenOf('building', 'civil')).toEqual(['floor', 'room']);
    expect(childrenOf('land', 'civil')).toEqual([]);
    expect(childrenOf('department', 'civil')).toEqual([]);
  });

  it('finds the edge between a parent and child, and nothing else', () => {
    expect(stepFor('campus', 'department')).toEqual({
      table: 'department',
      parent: 'campus',
      fk: 'campus_id',
    });
    expect(stepFor('institution', 'campus')?.fk).toBe('institution_id');
    expect(stepFor('department', 'campus')).toBeNull(); // edges are directed
    expect(stepFor('campus', 'room')).toBeNull();
    expect(stepFor('nowhere', 'campus')).toBeNull();
  });

  it('takes the first primary-key column, or empty for a composite key', () => {
    expect(firstPk(['campus_id'])).toBe('campus_id');
    expect(firstPk(['programme_id', 'specialization_id'])).toBe('programme_id');
    expect(firstPk([])).toBe('');
  });
});

describe('tablesIn / trimPathToBranch', () => {
  it('lists the root plus the tables of one flow', () => {
    expect([...tablesIn('educational')].sort()).toEqual(
      ['campus', 'department', 'institution', 'programme', 'programme_specialization'].sort(),
    );
    expect(tablesIn('civil').has('room')).toBe(true);
    expect(tablesIn('civil').has('department')).toBe(false);
    expect(tablesIn('educational').has('building')).toBe(false);
  });

  it('keeps a path that belongs to the flow, and cuts one that leaves it', () => {
    const eduPath = [institution, campus, department, programme];
    expect(trimPathToBranch(eduPath, 'educational')).toEqual(eduPath);
    // Switching to civil keeps only what both flows share: institution + campus.
    expect(trimPathToBranch(eduPath, 'civil')).toEqual([institution, campus]);

    const civilPath = [institution, campus, land, building];
    expect(trimPathToBranch(civilPath, 'civil')).toEqual(civilPath);
    expect(trimPathToBranch(civilPath, 'educational')).toEqual([institution, campus]);
  });

  it('cuts at the first foreign table and leaves the input untouched', () => {
    const path = [institution, department, programme];
    expect(trimPathToBranch(path, 'civil')).toEqual([institution]);
    expect(path).toHaveLength(3);
    expect(trimPathToBranch([], 'educational')).toEqual([]);
    expect(trimPathToBranch([department], 'civil')).toEqual([]);
  });
});

describe('inheritForeignKeys', () => {
  it('inherits the required parent from the deepest ancestor inside it', () => {
    expect(inheritForeignKeys([institution, campus], 'department')).toEqual({
      values: { campus_id: '2' },
      hidden: ['campus_id'],
    });
    expect(inheritForeignKeys([institution, campus, department], 'programme')).toEqual({
      values: { department_id: '3' },
      hidden: ['department_id'],
    });
    expect(
      inheritForeignKeys([institution, campus, department, programme], 'programme_specialization'),
    ).toEqual({ values: { programme_id: '4' }, hidden: ['programme_id'] });
  });

  it('inherits an optional parent from any ancestor in the path', () => {
    // There is no floor -> room edge (a room hangs off its building), so the
    // required building_id is not inherited from inside a floor: it stays a
    // visible field. The optional floor_id is inherited from the floor node.
    expect(inheritForeignKeys([institution, campus, building, floor], 'room')).toEqual({
      values: { floor_id: '30' },
      hidden: ['floor_id'],
    });
  });

  it('inherits an optional parent only when the path passes through it', () => {
    // A room added from a building still offers the floor as a choice.
    expect(inheritForeignKeys([institution, campus, building], 'room')).toEqual({
      values: { building_id: '20' },
      hidden: ['building_id'],
    });
    // A building whose path passes through a land parcel inherits land_id.
    // (Likewise there is no land -> building edge, so campus_id — whose step
    // is campus -> building — is not inherited from inside the land node.)
    expect(inheritForeignKeys([institution, campus, land], 'building')).toEqual({
      values: { land_id: '9' },
      hidden: ['land_id'],
    });
    expect(inheritForeignKeys([institution, campus], 'building')).toEqual({
      values: { campus_id: '2' },
      hidden: ['campus_id'],
    });
  });

  it('hides nothing when the path decides no foreign key', () => {
    expect(inheritForeignKeys([], 'department')).toEqual({ values: {}, hidden: [] });
    expect(inheritForeignKeys([institution], 'room')).toEqual({ values: {}, hidden: [] });
    expect(inheritForeignKeys([institution, campus], 'unknown_table')).toEqual({
      values: {},
      hidden: [],
    });
  });

  it('skips empty ancestor values rather than injecting a blank key', () => {
    const blankCampus = node('campus', 2, { campus_id: '' });
    const withKey = node('institution', 1, { campus_id: 7 });
    expect(inheritForeignKeys([withKey, blankCampus], 'department')).toEqual({
      values: { campus_id: '7' },
      hidden: ['campus_id'],
    });
  });
});

describe('rowLabel / rowDetail', () => {
  it('prefers a *_name column over the lookup label', () => {
    expect(rowLabel({ institution_name: 'City College', institution_code: 'CC' }, ['institution_id'], 'CC')).toBe(
      'City College',
    );
  });

  it('falls back to the lookup label, then to the key', () => {
    expect(rowLabel({ institution_code: 'CC' }, ['institution_id'], 'CC')).toBe('CC');
    expect(rowLabel({ campus_id: 5 }, ['campus_id'], undefined)).toBe('5');
    expect(rowLabel({ a: 1, b: 2 }, ['a', 'b'], undefined)).toBe('1 / 2');
    expect(rowLabel({}, ['campus_id'], undefined)).toBe('—');
  });

  it('ignores a blank *_name column', () => {
    expect(rowLabel({ programme_name: '', programme_code: 'BTECH' }, ['programme_id'], 'B.Tech')).toBe('B.Tech');
  });

  it('joins code/number/type fields, skipping blanks and the primary label', () => {
    expect(rowDetail({ institution_code: 'CC', institution_type: 'PUBLIC', institution_name: 'City' }, 'City College')).toBe(
      'CC · PUBLIC',
    );
    expect(rowDetail({ programme_code: 'City College' }, 'City College')).toBeNull();
    expect(rowDetail({ x_code: '  ', y_number: null }, 'primary')).toBeNull();
    expect(rowDetail({ campus_id: 5 }, 'primary')).toBeNull();
  });
});

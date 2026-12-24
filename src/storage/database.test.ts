// @vitest-environment node
import { newDocument } from '@/editor/documentStore';
import { beforeEach, describe, expect, it } from 'vitest';
import { deleteProjectRecord, writeProject, getDatabase, listProjectSummaries, type StoredProjectSummary } from './database';

const project = (id: string, updatedAt: number): StoredProjectSummary => ({
  id, name: id, format: { name: 'Square', width: 100, height: 100 },
  slideCount: 1, createdAt: 0, updatedAt,
});

describe('project index migration', () => {
  beforeEach(async () => {
    const db = await getDatabase();
    await db.clear('documents');
    await db.clear('projectIndex');
  });

  it('keeps unmigrated projects and prefers updated summaries without duplicates', async () => {
    const db = await getDatabase();
    await db.put('documents', [project('old-a', 1), project('old-b', 2)], 'projectIndex');
    await db.put('projectIndex', { ...project('old-a', 4), name: 'Renamed' }, 'old-a');
    await db.put('projectIndex', project('new', 3), 'new');
    expect(await listProjectSummaries()).toEqual([
      { ...project('old-a', 4), name: 'Renamed' }, project('new', 3), project('old-b', 2),
    ]);
  });

  it('handles an empty project library', async () => {
    expect(await listProjectSummaries()).toEqual([]);
  });
});

it('deletes every current and legacy record without resurrecting a migrated summary', async () => {
  const db = await getDatabase();
  const doc = newDocument();
  const keep = project('keep', 1);
  await db.put('documents', [keep, project(doc.id, 2)], 'projectIndex');
  await db.put('documents', doc, `project:${doc.id}`);
  await db.put('legacyBackups', doc, doc.id);
  await writeProject(doc, project(doc.id, 3));
  await deleteProjectRecord(doc.id);
  expect(await listProjectSummaries()).toEqual([keep]);
  expect(await db.get('documents', 'projectIndex')).toEqual([keep]);
  expect(await db.get('documents', `project:${doc.id}`)).toBeUndefined();
  for (const store of ['legacyBackups', 'projectIndex', 'projects'] as const) {
    expect(await db.get(store, doc.id)).toBeUndefined();
  }
});

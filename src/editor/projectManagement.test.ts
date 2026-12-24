// @vitest-environment node
import { Blob as NodeBlob } from 'node:buffer';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { assetRepository } from '@/assets/indexeddb/IndexedDbAssetRepository';
import { getDatabase, listProjectSummaries, readProject } from '@/storage/database';
import { useDocumentStore } from './documentStore';

const editor = useDocumentStore.getState;
beforeEach(async () => {
  vi.stubGlobal('Blob', NodeBlob);
  await editor().newProject(undefined, 'Trip');
});
afterEach(async () => {
  await editor().closeProject();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

it('persists trimmed names on active and closed projects, including their summaries', async () => {
  const { id } = editor().doc;
  await editor().renameProjectById(id, '  Paris  ');
  expect(editor().doc.name).toBe('Paris');
  expect(await readProject(id)).toMatchObject({ name: 'Paris' });
  await editor().closeProject();
  await editor().renameProjectById(id, '  Florence  ');
  const saved = await readProject(id);
  expect(saved?.name).toBe('Florence');
  expect(editor().projects.find((p) => p.id === id)).toMatchObject({ name: 'Florence', updatedAt: saved?.updatedAt });
  expect(editor().activeProjectId).toBeNull();
});

const photo = (projectId: string, hash: string) => assetRepository.commit({
  file: new Blob([hash]), thumbnail: new Blob(['thumb']), name: hash, mime: 'image/jpeg', width: 10, height: 10, hash,
}, projectId);

it('shares placed, background and library media, then removes only the last reference', async () => {
  const { id } = editor().doc;
  const placed = await photo(id, 'placed');
  const unused = await photo(id, 'unused');
  const background = await photo('other', 'background');
  editor().addImageLayer(placed.id, placed);
  editor().setBackground({ kind: 'image', assetId: background.id, color: '#000000', blur: 0, dim: 0 });
  await editor().closeProject();
  const copy = await editor().duplicateProjectById(id);
  expect(copy.name).toBe('Trip copy');
  expect(copy.id).not.toBe(id);
  expect(editor().activeProjectId).toBeNull();
  expect(await readProject(copy.id)).toMatchObject({ name: copy.name, layers: editor().doc.layers, revision: 0 });
  expect((await assetRepository.listMetadata(copy.id)).map((a) => a.id)).toEqual([placed.id, unused.id, background.id]);
  const unique = await photo(id, 'unique');
  await editor().deleteProjectById(id);
  expect(await readProject(id)).toBeUndefined();
  expect(await assetRepository.listMetadata(id)).toEqual([]);
  expect(await assetRepository.readMetadata(unique.id)).toBeUndefined();
  expect(await (await assetRepository.readOriginal(placed.id))?.text()).toBe('placed');
  await editor().deleteProjectById(copy.id);
  expect(await assetRepository.readMetadata(placed.id)).toBeUndefined();
  expect(await assetRepository.readMetadata(unused.id)).toBeUndefined();
  expect(await assetRepository.readMetadata(background.id)).toBeDefined();
});

it('closes an active project and drains queued saves before deletion', async () => {
  const { id } = editor().doc;
  const saving = editor().saveToDisk();
  await editor().deleteProjectById(id);
  await saving;
  expect(editor().activeProjectId).toBeNull();
  expect(await readProject(id)).toBeUndefined();
  expect((await listProjectSummaries()).some((p) => p.id === id)).toBe(false);
});

it('duplicates legacy slides without opening them', async () => {
  const { format, createdAt, updatedAt } = editor().doc;
  const legacy = { id: 'legacy', name: ' Legacy ', format, createdAt, updatedAt, slides: [{ id: 's', background: { kind: 'transparent' as const }, layers: [] }] };
  const db = await getDatabase();
  await db.put('documents', legacy, 'project:legacy');
  const copy = await editor().duplicateProjectById(legacy.id);
  expect(await readProject(copy.id)).toMatchObject({ name: 'Legacy copy', schemaVersion: 2, slideOrder: ['s'] });
  expect(await db.get('legacyBackups', legacy.id)).toEqual(legacy);
});

it('rolls back an interrupted copy while retaining the complete source library', async () => {
  const { id } = editor().doc;
  const first = await photo(id, 'rollback-one');
  await photo(id, 'rollback-two');
  const link = assetRepository.linkToProject.bind(assetRepository);
  const calls = vi.spyOn(assetRepository, 'linkToProject').mockImplementationOnce(link).mockRejectedValueOnce(new Error('Out of space'));
  await expect(editor().duplicateProjectById(id)).rejects.toThrow('Out of space');
  const copyId = calls.mock.calls[0][0];
  expect(await readProject(copyId)).toBeUndefined();
  expect(await assetRepository.listMetadata(copyId)).toHaveLength(0);
  expect(await assetRepository.listMetadata(id)).toHaveLength(2);
  expect(await assetRepository.readOriginal(first.id)).toBeDefined();
});

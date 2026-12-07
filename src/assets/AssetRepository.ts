import type { AssetMeta } from '@/types';

export interface PreparedAsset {
  file: Blob;
  /** Untouched bytes kept beside a converted editing rendition (HEIC → JPEG). */
  sourceFile?: Blob;
  thumbnail: Blob;
  hash: string;
  width: number;
  height: number;
  mime: string;
  name: string;
  mediaKind?: 'image' | 'gif' | 'video';
  duration?: number;
  /** Original name and type when import converted the file. */
  sourceName?: string;
  sourceMime?: string;
}

/** What import keeps about the picked file when it converts it before preparation. */
export type ImportSource = Pick<PreparedAsset, 'sourceFile' | 'sourceName' | 'sourceMime' | 'hash'>;

export interface ProjectAssetScope {
  projectId: string;
  assetIds: string[];
}

export interface AssetRepository {
  listMetadata(projectId?: string): Promise<AssetMeta[]>;
  readMetadata(id: string): Promise<AssetMeta | undefined>;
  findByHash(hash: string): Promise<AssetMeta | undefined>;
  isLinkedToProject(projectId: string, assetId: string): Promise<boolean>;
  linkToProject(projectId: string, assetId: string): Promise<void>;
  needsProjectScopeMigration(): Promise<boolean>;
  migrateProjectScopes(scopes: ProjectAssetScope[], fallbackProjectId?: string): Promise<void>;
  readOriginal(id: string): Promise<Blob | undefined>;
  readThumbnail(id: string): Promise<Blob | undefined>;
  writeThumbnail(id: string, thumbnail: Blob): Promise<void>;
  commit(prepared: PreparedAsset, projectId: string): Promise<AssetMeta>;
  remove(id: string, projectId: string): Promise<boolean>;
}

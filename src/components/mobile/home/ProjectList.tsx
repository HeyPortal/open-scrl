import { useId, useMemo, useState } from 'react';
import { DropdownMenu } from '../../Menu';
import { FolderOpen, MoreHorizontal, Loader2, Search, X } from 'lucide-react';
import type { ProjectSummary } from '@/store/editor';
import { useProjectRestore } from '../../home/useProjectRestore';
import { ProjectPreview } from '../../home/ProjectPreview';
import { filterProjects, fullDate, projectMeta, relativeTime, sortProjects, type SortKey, stripCount } from '../../home/projectDisplay';

import { DeleteProjectDialog, RenameProjectDialog } from './ProjectDialogs';

/** Search only earns its space once the list is long enough to need it. */
const SEARCH_THRESHOLD = 3;

interface ProjectActions {
  onRename: (project: ProjectSummary, name: string) => void;
  onDuplicate: (project: ProjectSummary) => void;
  onRemove: (project: ProjectSummary) => void;
  onBackup: (project: ProjectSummary) => Promise<void>;
}

interface ProjectRowProps extends Pick<ProjectActions, 'onDuplicate' | 'onBackup'> {
  project: ProjectSummary;
  isOpening: boolean;
  busy: boolean;
  now: number;
  onOpen: () => void;
  onAskRename: () => void;
  onAskDelete: () => void;
}

function ProjectRow({ project, isOpening, busy, now, onOpen, onAskRename, onAskDelete, onDuplicate, onBackup }: ProjectRowProps) {
  const metaId = useId();
  return (
    <li className="flex items-center">
      <button
        type="button"
        onClick={onOpen}
        disabled={busy}
        aria-busy={isOpening}
        aria-label={`Open ${project.name}`}
        aria-describedby={metaId}
        className="home-prow"
      >
        <span className="home-well home-prow-well">
          <ProjectPreview project={project} size="thumb" count={stripCount(project.format, project.slideCount, 1.8, 3)} />
          {isOpening && (
            <span className="home-opening">
              <Loader2 size={18} className="animate-spin text-accent" aria-hidden />
            </span>
          )}
        </span>
        <span className="home-prow-body" id={metaId}>
          <span className="home-prow-name">{project.name}</span>
          <span className="home-prow-meta">{projectMeta(project)}</span>
          <span className="home-prow-time" title={fullDate(project.updatedAt)}>Edited {relativeTime(project.updatedAt, now)}</span>
        </span>
      </button>
      <DropdownMenu
        label={`Project actions for ${project.name}`}
        className="home-prow-more"
        disabled={busy}
        align="end"
        items={[
          { label: 'Open', onSelect: onOpen },
          { label: 'Rename', onSelect: onAskRename },
          { label: 'Duplicate', onSelect: () => onDuplicate(project) },
          { label: 'Back up', onSelect: () => void onBackup(project) },
          { separator: true },
          { label: 'Delete', danger: true, onSelect: onAskDelete },
        ]}
      >
        <MoreHorizontal size={20} aria-hidden />
      </DropdownMenu>
    </li>
  );
}

interface ProjectListProps extends ProjectActions {
  projects: ProjectSummary[];
  openingId: string | null;
  busy: boolean;
  now: number;
  onOpen: (project: ProjectSummary) => void;
}

/** First visit: what a carousel looks like, and the way back in for anyone with a backup. */
function EmptyProjects() {
  const { busy, pick } = useProjectRestore();
  return (
    <div className="home-phone-empty">
      <div className="home-phone-empty-strip" aria-hidden><span /><span /><span /></div>
      <h3 className="home-empty-title">No carousels yet</h3>
      <p>Carousels you create appear here.</p>
      <button type="button" className="home-link" disabled={busy} onClick={pick}>
        {busy ? <Loader2 size={15} className="animate-spin" aria-hidden /> : <FolderOpen size={15} aria-hidden />} Restore backup
      </button>
    </div>
  );
}

export function ProjectList({ projects, openingId, busy, now, onOpen, onRename, onRemove, onDuplicate, onBackup }: ProjectListProps) {
  const [query, setQuery] = useState('');
  const showSearch = projects.length > SEARCH_THRESHOLD;
  const term = showSearch ? query : '';
  const [asking, setAsking] = useState<{ kind: 'rename' | 'delete'; project: ProjectSummary } | null>(null);
  const [sort, setSort] = useState<SortKey>('updated');
  const visible = useMemo(() => sortProjects(filterProjects(projects, term), sort), [projects, term, sort]);

  return (
    <section aria-labelledby="home-projects-title" className="home-section">
      <div className="home-section-head">
        <h2 id="home-projects-title" className="home-section-title">
          Recent projects
          {projects.length > 0 && <span className="home-count">{projects.length}</span>}
        </h2>
        {projects.length > 1 && (
          <select aria-label="Sort projects" className="home-psort" value={sort} onChange={(event) => setSort(event.target.value as SortKey)}>
            <option value="updated">Last edited</option>
            <option value="created">Date created</option>
            <option value="name">Name</option>
          </select>
        )}
      </div>

      {showSearch && (
        <div className="home-psearch">
          <Search size={17} aria-hidden />
          <input
            type="search"
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            placeholder="Search projects"
            aria-label="Search projects"
            autoComplete="off"
            autoCorrect="off"
            autoCapitalize="none"
            spellCheck={false}
            enterKeyHint="search"
          />
          {query && visible.length > 0 && (
            <button type="button" aria-label="Clear search" onClick={() => setQuery('')}>
              <span aria-hidden><X size={12} strokeWidth={2.5} /></span>
            </button>
          )}
        </div>
      )}

      <div className="home-plist">
        {projects.length === 0 ? (
          <EmptyProjects />
        ) : visible.length === 0 ? (
          <div role="status" className="home-nomatch">
            <span>No projects match “{query.trim()}”.</span>
            <button type="button" className="home-link" onClick={() => setQuery('')}>
              <X size={14} aria-hidden />
              Clear search
            </button>
          </div>
        ) : (
          <ul className="home-plist-rows">
            {visible.map((project) => (
              <ProjectRow
                key={project.id}
                onDuplicate={onDuplicate}
                onBackup={onBackup}
                onAskRename={() => setAsking({ kind: 'rename', project })}
                onAskDelete={() => setAsking({ kind: 'delete', project })}
                project={project}
                isOpening={openingId === project.id}
                busy={busy}
                now={now}
                onOpen={() => onOpen(project)}
              />
            ))}
          </ul>
        )}
      </div>
      {asking?.kind === 'rename' && <RenameProjectDialog project={asking.project} onRename={onRename} onClose={() => setAsking(null)} />}
      {asking?.kind === 'delete' && <DeleteProjectDialog project={asking.project} onBackup={onBackup} onDelete={onRemove} onClose={() => setAsking(null)} />}
    </section>
  );
}

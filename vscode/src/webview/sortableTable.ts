export type SortColumnType = 'text' | 'number';
export type SortDirection = 'ascending' | 'descending';

export interface SortableColumnSpec {
  label: string;
  type: SortColumnType;
  align?: 'left' | 'right';
  sortable?: boolean;
  className?: string;
}

export interface TableSortState {
  colIndex: number;
  direction: SortDirection;
}

export interface WireSortableTableOptions {
  initialSort?: TableSortState & { alreadySorted?: boolean };
  onSortChange?: (state: TableSortState) => void;
}

const textCollator = new Intl.Collator(undefined, {
  numeric: true,
  sensitivity: 'base',
});

/**
 * Compares two raw cell values according to column type and sort direction.
 */
export function compareSortValues(
  a: string,
  b: string,
  type: SortColumnType,
  direction: SortDirection,
): number {
  const factor = direction === 'ascending' ? 1 : -1;
  if (type === 'number') {
    const na = Number.parseFloat(a);
    const nb = Number.parseFloat(b);
    const aValid = Number.isFinite(na);
    const bValid = Number.isFinite(nb);
    if (aValid && bValid) {
      if (na !== nb) return factor * (na - nb);
      return 0;
    }
    if (aValid) return -1;
    if (bValid) return 1;
  }
  const aEmpty = a.trim().length === 0;
  const bEmpty = b.trim().length === 0;
  if (aEmpty && bEmpty) return 0;
  if (aEmpty) return 1;
  if (bEmpty) return -1;
  return factor * textCollator.compare(a, b);
}

/**
 * Returns a new sorted array of rows using pre-extracted values for stable,
 * fast sorting without repeated DOM reads inside the comparator.
 */
export function sortRowsByColumn<TRow>(
  rows: readonly TRow[],
  extractValue: (row: TRow) => string,
  type: SortColumnType,
  direction: SortDirection,
): TRow[] {
  const keyed = rows.map((row, index) => ({
    row,
    index,
    value: extractValue(row),
  }));
  keyed.sort((a, b) => {
    const cmp = compareSortValues(a.value, b.value, type, direction);
    return cmp !== 0 ? cmp : a.index - b.index;
  });
  return keyed.map((entry) => entry.row);
}

/**
 * Creates a `<thead />` row populated with accessible `<button>` sort controls
 * (per Modern Web Guidance `sortable-table`: `aria-description="Sortable"`,
 * `commandfor` + `command="--sort"`, decorative `aria-hidden="true"` sort
 * icon driven by `th[aria-sort]` in CSS).
 */
export function buildSortableTableHead(
  tableId: string,
  columns: readonly SortableColumnSpec[],
): HTMLTableSectionElement {
  const thead = document.createElement('thead');
  const tr = document.createElement('tr');
  columns.forEach((col, colIndex) => {
    const th = document.createElement('th');
    th.scope = 'col';
    th.dataset.type = col.type;
    th.dataset.colIndex = String(colIndex);
    if (col.align === 'right') {
      th.classList.add('pp-num');
    }
    if (col.className) {
      th.classList.add(col.className);
    }

    if (col.sortable === false) {
      th.textContent = col.label;
    } else {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'pp-sort-btn';
      btn.title = `Sort table by ${col.label}`;
      btn.setAttribute('aria-description', 'Sortable');
      btn.setAttribute('commandfor', tableId);
      btn.setAttribute('command', '--sort');
      btn.dataset.colIndex = String(colIndex);

      const textSpan = document.createElement('span');
      textSpan.className = 'pp-sort-label';
      textSpan.textContent = col.label;

      const iconSpan = document.createElement('span');
      iconSpan.className = 'pp-sort-indicator';
      iconSpan.setAttribute('aria-hidden', 'true');

      btn.append(textSpan, iconSpan);
      th.appendChild(btn);
    }
    tr.appendChild(th);
  });
  thead.appendChild(tr);
  return thead;
}

/**
 * Enhances a semantic `<table>` with accessible column sorting:
 * - Wires invoker commands (`command` event with `--sort`) when supported, and
 *   falls back to `click` listeners otherwise (never double-firing).
 * - Sets `aria-sort="ascending" | "descending"` on the active `<th>` only.
 * - Reorders existing `<tr>` DOM nodes in-place via `moveBefore` (falling back
 *   to `appendChild`) so row state and focus are preserved.
 * - Announces the new sort order via an optional `role="status"` live region.
 */
export function wireSortableTable(
  table: HTMLTableElement,
  statusEl?: HTMLElement,
  options: WireSortableTableOptions = {},
): void {
  const getHeaderCells = (): HTMLTableCellElement[] => {
    const thead =
      table.tHead ??
      (Array.from(table.children).find(
        (c) => c.tagName === 'THEAD',
      ) as HTMLTableSectionElement | undefined);
    const headerRow = (thead?.rows?.[0] ?? thead?.children[0]) as
      | HTMLTableRowElement
      | undefined;
    if (!headerRow) return [];
    const cells: HTMLTableCellElement[] = headerRow.cells
      ? Array.from(headerRow.cells)
      : (Array.from(headerRow.children) as HTMLTableCellElement[]);
    return cells;
  };

  const getBodySection = (): HTMLTableSectionElement | null => {
    const body =
      table.tBodies?.[0] ??
      (Array.from(table.children).find(
        (c) => c.tagName === 'TBODY',
      ) as HTMLTableSectionElement | undefined);
    return body ?? null;
  };

  const getRowCells = (row: Element): HTMLElement[] => {
    const htmlRow = row as HTMLTableRowElement;
    if (htmlRow.cells) return Array.from(htmlRow.cells);
    return Array.from(row.children) as HTMLElement[];
  };

  const applySort = (
    effectiveIndex: number,
    direction: SortDirection,
    params: { announce?: boolean; label?: string; skipReorder?: boolean } = {},
  ): void => {
    const headers = getHeaderCells();
    const th = headers[effectiveIndex];
    if (!th) return;

    const tbody = getBodySection();
    if (!tbody) return;

    for (const header of headers) {
      header.removeAttribute('aria-sort');
    }
    th.setAttribute('aria-sort', direction);

    const existingRows =
      tbody.rows && tbody.rows.length > 0
        ? Array.from(tbody.rows)
        : (Array.from(tbody.children) as HTMLTableRowElement[]);

    if (!params.skipReorder) {
      const colType: SortColumnType =
        th.dataset.type === 'number' ? 'number' : 'text';

      const ordered = sortRowsByColumn(
        existingRows,
        (row) => {
          const cell = getRowCells(row)[effectiveIndex];
          if (!cell) return '';
          return cell.dataset.value ?? cell.textContent?.trim() ?? '';
        },
        colType,
        direction,
      );

      const moveBefore = (
        tbody as unknown as {
          moveBefore?: (node: Node, ref: Node | null) => void;
        }
      ).moveBefore;

      if (typeof moveBefore === 'function') {
        for (const row of ordered) {
          moveBefore.call(tbody, row, null);
        }
      } else {
        for (const row of ordered) {
          tbody.appendChild(row);
        }
      }
    }

    if (params.announce && statusEl) {
      const label = params.label ?? th.textContent?.trim() ?? 'column';
      statusEl.textContent = `Sorted by ${label}, ${direction}, ${existingRows.length} rows`;
    }
  };

  const sortBy = (button: HTMLElement): void => {
    const headers = getHeaderCells();
    const colIndex = Number.parseInt(button.dataset.colIndex ?? '-1', 10);
    const th =
      (typeof button.closest === 'function' ? button.closest('th') : null) ??
      (colIndex >= 0 ? headers[colIndex] : null);
    if (!th) return;

    const effectiveIndex =
      typeof (th as HTMLTableCellElement).cellIndex === 'number' &&
      (th as HTMLTableCellElement).cellIndex >= 0
        ? (th as HTMLTableCellElement).cellIndex
        : colIndex;
    if (effectiveIndex < 0) return;

    const direction: SortDirection =
      th.getAttribute('aria-sort') === 'ascending' ? 'descending' : 'ascending';

    applySort(effectiveIndex, direction, {
      announce: true,
      label: button.textContent?.trim() ?? 'column',
    });
    options.onSortChange?.({ colIndex: effectiveIndex, direction });
  };

  if (options.initialSort) {
    applySort(options.initialSort.colIndex, options.initialSort.direction, {
      announce: false,
      skipReorder: Boolean(options.initialSort.alreadySorted),
    });
  }

  table.addEventListener('command', (event: Event) => {
    const cmdEvent = event as Event & {
      command?: string;
      source?: HTMLElement | null;
    };
    if (cmdEvent.command === '--sort' && cmdEvent.source) {
      sortBy(cmdEvent.source);
    }
  });

  const supportsInvokerCommands =
    typeof HTMLButtonElement !== 'undefined' &&
    'commandForElement' in HTMLButtonElement.prototype;

  if (!supportsInvokerCommands) {
    const headers = getHeaderCells();
    for (const th of headers) {
      const btn = Array.from(th.children).find(
        (child) =>
          child.tagName === 'BUTTON' &&
          child.getAttribute('command') === '--sort',
      ) as HTMLElement | undefined;
      if (btn) {
        btn.addEventListener('click', () => sortBy(btn));
      }
    }
  }
}

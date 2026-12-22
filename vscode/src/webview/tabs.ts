/**
 * Accessible WAI-ARIA tablist helper supporting roving `tabindex`,
 * `ArrowLeft`/`ArrowRight`/`Home`/`End` keyboard navigation, and automatic
 * `scrollIntoView` on single-row scrollable tablists.
 */
export function wireAccessibleTabs<T extends string>(options: {
  tablist: HTMLElement;
  tabs: readonly HTMLButtonElement[];
  panels: ReadonlyMap<T, HTMLElement>;
  initialTab: T;
  onSelect: (tabId: T) => void;
}): { selectTab: (tabId: T, focus?: boolean) => void; getActiveTab: () => T } {
  const { tablist, tabs, panels, onSelect } = options;
  let activeTab: T = options.initialTab;

  const selectTab = (tabId: T, focus = false): void => {
    activeTab = tabId;
    for (const tab of tabs) {
      const id = tab.dataset.tab as T;
      const isSelected = id === tabId;
      tab.setAttribute('aria-selected', isSelected ? 'true' : 'false');
      tab.tabIndex = isSelected ? 0 : -1;
      if (isSelected) {
        tab.scrollIntoView({ block: 'nearest', inline: 'nearest' });
        if (focus) tab.focus();
      }
    }
    for (const [id, panel] of panels.entries()) {
      const isSelected = id === tabId;
      panel.hidden = !isSelected;
      if (isSelected) {
        panel.setAttribute('tabindex', '0');
      } else {
        panel.removeAttribute('tabindex');
      }
    }
    onSelect(tabId);
  };

  tablist.addEventListener('click', (e) => {
    const btn = (e.target as HTMLElement | null)?.closest<HTMLButtonElement>(
      '[role="tab"]',
    );
    if (!btn || !btn.dataset.tab) return;
    selectTab(btn.dataset.tab as T, false);
  });

  tablist.addEventListener('keydown', (e) => {
    const currentIndex = tabs.findIndex((t) => t === document.activeElement);
    if (currentIndex === -1) return;

    let nextIndex: number | null = null;
    if (e.key === 'ArrowRight') {
      nextIndex = (currentIndex + 1) % tabs.length;
    } else if (e.key === 'ArrowLeft') {
      nextIndex = (currentIndex - 1 + tabs.length) % tabs.length;
    } else if (e.key === 'Home') {
      nextIndex = 0;
    } else if (e.key === 'End') {
      nextIndex = tabs.length - 1;
    }

    if (nextIndex !== null) {
      e.preventDefault();
      const targetTab = tabs[nextIndex];
      if (targetTab?.dataset.tab) {
        selectTab(targetTab.dataset.tab as T, true);
      }
    }
  });

  selectTab(options.initialTab, false);
  return {
    selectTab,
    getActiveTab: () => activeTab,
  };
}

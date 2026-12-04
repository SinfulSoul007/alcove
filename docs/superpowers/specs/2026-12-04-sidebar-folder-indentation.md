# Live folder indentation

In the dedicated VM, the current WebKit preview reproduces a stale layout when
a pin moves between the ungrouped shelf and a folder. A pin created at the root
keeps its root indentation after moving into a folder. After a normal cold
restart, it gains the expected 11-point inset. Moving that restored child back
to Ungrouped then incorrectly retains its child inset. Folder collapse and the
Move to Folder checkmark confirm that the model assignment itself is current.

The current view builds root tabs as a plain SidebarTabRow and children as that
row with an extra padding wrapper. Both use the same saved-row identity in a
LazyVStack. The observed inset follows the original row construction rather than
the current folder depth. A first candidate made only that wrapper consistent;
the live VM move still failed, so wrapper consistency alone is insufficient.

Project the existing ordered folder tree, tabs and empty-folder placeholders
into one row list. Render it through a single ForEach, so a tab retains the same
parent while its depth changes. Preserve the existing tab/folder identifiers,
with a distinct identifier for each empty-folder placeholder. Zero inset at the
root and the existing capped depth inset become values on the same tab-row
construction. Qualify this structural hypothesis against the actual live moves.

Keep row identity, selection, rename state, drag/drop, folder collapse, scrolling,
width limits and motion settings. Do not force a whole-sidebar rebuild, add
timers, disable motion or recreate the page. Confirm live root-to-folder and
folder-to-root moves without restarting; retain the existing sidebar layout
regressions. A failed candidate requires further investigation, not a claim that
the layout is fixed. This visual repair does not qualify the complete browser.

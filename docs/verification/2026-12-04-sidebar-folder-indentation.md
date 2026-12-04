# Live folder indentation verification

Implementation: `49c8e0fad508605c6a01c4295b0e56f824b7c5d2` on
`fix/sidebar-folder-indentation`.

Moving a pin between Ungrouped and a folder could leave its previous indentation
on screen until the app restarted. The fix projects saved tabs, folder headers
and empty-folder placeholders into one ordered list. A tab keeps one ForEach
parent and its existing identity while its depth changes. It does not recreate
the sidebar or page, or disable motion.

The original defect was reproduced in the dedicated VM in both directions. A
wrapper-only candidate still failed the live move and was rejected; its run
`47330794527` is cancelled. The final candidate is diagnostic source
`a02079ba590ed4f11fe4822334955caae54cfc06`, whose tracked tree differs from the
implementation checkpoint only in the disposable CI workflow.

## Passing scope

The normal preview app built successfully in the dedicated VM. Its actual private
window passed these checks without restarting between moves:

- The same pin moves root → folder → Ungrouped → folder with current indentation.
- Moving into a nested folder adds the second inset.
- Collapsing its parent hides descendants and retains the active-tab marker;
  expanding restores the nested row.
- A favorite appears in its separate shelf; removing that favorite returns the
  pin to its nested folder.
- Inline rename commits the new name while preserving the nested row layout.

Original, unmodified PNGs independently confirm selected-fill edges at x19 for
the root, x30 for a child and x41 for a nested child. The rejected candidate's
child remained at x19. This is a static pixel comparison, not motion proof.
Normal saved metadata stayed preserved and locked after the unsigned rebuild;
the live checks used temporary private-window metadata.

[CI 47332629195](https://github.com/SinfulSoul007/alcove/actions/runs/47332629195)
completed the macOS 26 job successfully. The archive digest and all 639 tracked
source files were authenticated against Git before and after execution.

| Existing regression group | Passed assertions |
| --- | ---: |
| Sidebar interaction | 61 |
| Sidebar layout | 71 |
| Sidebar organization/layout | 101 |
| Native chrome | 56 |
| Total | 289 |

Artifact `15841725819`, 2,018,523 bytes,
SHA256 `c4887989118a68c1afcde52693acaf24626b437e7cfaed85517b05ec0911ab3e`,
also retains ten static layout PNGs. A fresh read-only source review reported no
Critical, Important or Minor findings. The host performed compile-only checks;
no host GUI or Chromium runtime was executed.

## Pending scope

The macOS 15 job `145039899652` in that same run was still queued at this
checkpoint. Its result must be observed and authenticated before claiming
cross-OS qualification. Frame-by-frame animation quality, large-list performance,
unsaved-document preservation and the complete browser remain unqualified.

The separate full tab-lifecycle run `47324115804` is still required for its own
source snapshot; it does not include this later UI change. Native Chromium
startup, navigation/services, original uBlock and marketplace installation,
genuine runtime distribution and the remaining public-release gates stay open.

The ordinary push CI for the earlier native checkpoint, [run
47329306940](https://github.com/SinfulSoul007/alcove/actions/runs/47329306940),
has completed its named **Sidebar actual content motion** jobs with 35 passes
and five failures out of 40 on each OS. The failures concern bottom-inset paint
while hiding, and right/bottom document-pixel alignment while hiding and showing.
That source is `dec706b0047f144d0c45f987675d6dcc95bf29f7`, before this folder fix.
Those failed release gates remain visible; static sidebar results cannot clear
them. The ordinary push CI for this folder checkpoint is run `47334906365` and
was still queued when recorded. These runs are distinct from the focused sidebar
checks above.

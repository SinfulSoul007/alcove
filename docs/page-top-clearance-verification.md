# Pinned page clearance verification

The pinned sidebar now leaves the page at its existing eight-point outer
margin. The private disclosure and Find row take their own space. Collapsed
navigation keeps its native clearance. The only production change is the
pinned branch of the clearance expression in BrowserUI; popup controls and
native toolbar policy remain unchanged.

## Native evidence

The [final scoped run](https://github.com/SinfulSoul007/alcove/actions/runs/46413779107)
at `408e216067294447516620e88c729d3ec571e6cf` passes68 complete browser checks
and15 unchanged fullscreen checks on each of macOS15 and26:166 canonical
checks, zero failures, actual native exit0 and no process timeout.

The same compiled fixture first deliberately erases an edited form only on
the second collapse. Each negative run reaps68 checks with precisely six
expected preservation failures; its fresh ordinary run then passes68/0. The
dirty value differs from the HTML default and survives both collapse/repin
cycles, resizing, native top-page clicks and Find dismissal in normal/private
windows. Find accepts a native click and key. Disposable data cleanup passes.

Both artifact ZIP sizes and API digests were checked, along with428 executed
input hashes perOS against exact Git blobs, native exits and all24 owned-window
PNG hashes/process IDs. All20 unique raw images were directly viewed; four
first/second-collapse pairs are byte-identical. No image was edited or cropped.

| Runner | Artifact | SHA-256 |
| --- | --- | --- |
| macOS15 |15375627922|7ecf8878a720073f47d36012daf8f6f2a2b0726bac14d0227a5bdf17d7ad2163|
| macOS26 |15374864273|b4c13f774b03b5e721c2321c35038bf9c9c78ca9fb3a609475e9b242713881ce|

These are source-built production primary windows with app-posted native input
and the current-process compositor. They do not certify physical input,
ordinary installed apps, minimum macOS14, Intel hardware, every theme or full
browser/engine parity. Capture requests no broader screen permission.

## Diagnosis and review

An unchanged native chrome boundary experiment reproduced38/40-point page tops
on15/26. Omitting only pinned clearance produced8-point tops while native page
clicks still worked. A complete production-view baseline reproduced the eight
pinned/Find geometry failures before the product fix. Initial fixtures also
had private-width setup and a simulated-key expectation mistake; those
failures are retained separately and are not described as product bugs. The
[first fixed run](https://github.com/SinfulSoul007/alcove/actions/runs/46397169052)
passed142/0 before the review strengthened dirty-form coverage.

One fresh whole-change review found no Critical issue and one Important test
gap: the original form value was an HTML default and the sequence only
collapsed once. The single fix pass above proves the corrected boundary with
the negative control and fresh canonical runs. No second review was dispatched.

Deferred Minor: the collapsed geometry assertion currently has a lower bound.
A future extra row could pass; an exact measured native/banner upper bound
remains desirable. Current raw frames and metrics show no extra collapsed row.

## Decisions and integration limits

- Explicit isolated-index branch SHAs identify this change because the local
  checkout stays at the qualified release. Using checkout HEAD would assign
  evidence to the wrong commit.
- The eight unchanged geometry failures establish pre-fix RED despite two
  unrelated simulated-key expectation failures in that baseline. Their native
  event/expectation was corrected and the entire canonical suite passes; an
  uncorrected expectation would have blocked qualification.
- Installed and physical-input behavior remains a separate integration gate;
  otherwise installed-only defects could remain unobserved.
- Whole-browser and engine acceptance stays in the parent goal. This layout
  result provides no Chrome-extension or full-uBlock compatibility claim.

Normal consumer CI now requires the two page-layout jobs before packaging.
Full project, both-architecture package and ordinary installed checks are
required on the combined next-preview source before public distribution. The
public0.24 preview is unchanged by this development branch.

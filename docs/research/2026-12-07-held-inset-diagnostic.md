# Held WebKit inset diagnostic

The ordinary sidebar capture remains 35/40 at `b0352e472ce8127591e502dc171b3e74990d34a2`. Earlier authenticated captures show the native aperture and rendered document anchors updating out of step. The persistent-size prototype also retained anchor lag while compensating its local origin and ancestor clip. These observations do not identify the internal publication boundary. [Ordinary motion](https://github.com/SinfulSoul007/alcove/actions/runs/47778584061) · [Persistent prototype](https://github.com/SinfulSoul007/alcove/actions/runs/47775636730)

The manual `held-insets` diagnostic compares stationary WebKit ancestry with a controlled coupled AppKit clip/origin path. Both use the same fixed WebKit size, held public inset steps, owned nonpersistent document and unsaved draft. Full-window ScreenCaptureKit frames retain CSS viewport paint witnesses, corner anchors, a native aperture ruler, native geometry and getter/setter intervals. It requires independently calibrated endpoint geometry and early natural frame coverage. Sparse capture or unreadable witnesses produce an incomplete result. Observed lag in one arm does not establish its absence in another.

This is a controlled AppKit isolation. The original 40 BrowserUI motion checks remain required, with their original runner, scan regions and predicates. The diagnostic activates no production layout change.

```sh
gh workflow run ci.yml --repo SinfulSoul007/alcove \
  --ref feature/connection-information \
  -f suite=sidebar-diagnostics -f sidebar_diagnostic=held-insets
```

The job requires the existing disposable macOS 26 ARM64/Xcode 26.5/SDK 26.5 environment. Before its first native run, both compile modes passed SDK typechecking and compile/link-only checks, and five offline observation/path checks passed. No animation or native runtime qualification follows from those results.

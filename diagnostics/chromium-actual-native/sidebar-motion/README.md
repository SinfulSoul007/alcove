# Derived Chromium sidebar motion diagnostic

Select the manual `engine-derived-sidebar-motion` suite with the separately reviewed approval manifest and its exact SHA-256 for a successful derived engine build. The [shared hosted diagnostic instructions](../quick-browse/README.md) describe these inputs. The existing job verifies the producer run and original ZIP, checks the Git source before and after, and uses the ordinary derived product compile graph with a dedicated diagnostic entry. The distinct bundle identifier is `dev.openbrowser.chromium-derived-sidebar-motion`.

The fixture measures one ordinary private BrowserUI window through ScreenCaptureKit on the qualified macOS 26 ARM runner with Xcode/SDK 26.5. It reports 33 shared checks, one private-store-specific check and six WebKit-only criteria as inapplicable. The owned loopback serves the exact original page stimulus and a blank background page. The process uses a fresh private scratch directory. A measured paint failure remains RED. Setup, calibration or capture-integrity failure yields an incomplete run.

The run retains `native-diagnostic.json`, bounded logs and the untruncated `sidebar-motion-capture.zip` (up to 48 MiB). The archive contains only capture evidence such as full-frame PNGs, recorded frame metrics and capture receipts. Periodic PNGs allow independent pixel replay on that subset. The capture describes an instrumented diagnostic and has no installed ordinary-app qualification.

Run the portable recipe, receipt and archive checks with `python3 -B diagnostics/chromium-actual-native/quick-browse/offline_hosted_quick_checks.py`.

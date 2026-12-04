#if canImport(ArdiaCore)
import BrowserCore

/// Compile-only composition proof. This function is never executed on the host.
@MainActor func checkChromiumProfileBindingComposition(runtime: ChromiumApplicationRuntime) {
    let adapter = ChromiumProfileBindingsRuntime(runtime: runtime)
    let _: any BrowserProfileBindingRuntime = adapter
    _ = BrowserProfileBindings(runtime: adapter)
}
#endif

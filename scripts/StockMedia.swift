import AppKit
import WebKit
@main struct StockMedia {
    @MainActor static func main() {
        setbuf(stdout,nil)
        let app=NSApplication.shared
        let regular=CommandLine.arguments.contains("regular")
        app.setActivationPolicy(regular ? .regular : .prohibited)
        Task { @MainActor in
            do {try await run(regular: regular); exit(0)} catch {print("STOCK_ERROR",error);exit(1)}
        }
        app.run();exit(1)
    }
    @MainActor static func run(regular: Bool) async throws {
        let config=WKWebViewConfiguration();config.websiteDataStore = .nonPersistent();config.mediaTypesRequiringUserActionForPlayback=[]
        let web=WKWebView(frame:NSRect(x:0,y:0,width:800,height:600),configuration:config)
        let window=NSWindow(contentRect:web.frame,styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.contentView=web;window.orderFrontRegardless()
        if regular { NSApp.activate() }
        defer {window.contentView=nil;window.close()}
        let url=URL(string:ProcessInfo.processInfo.environment["ALCOVE_LIVE_MEDIA_URL"]!)!
        web.load(URLRequest(url:url))
        let deadline=ContinuousClock.now.advanced(by:.seconds(15))
        while ContinuousClock.now<deadline {
            if !web.isLoading,(try? await web.evaluateJavaScript("document.getElementById('player')!==null")) as? Bool == true {break}
            try await Task.sleep(for:.milliseconds(20))
        }
        func observe(_ stage:String) async throws {
            let state=await withCheckedContinuation { r in web.requestMediaPlaybackState {r.resume(returning:$0)} }
            let dom=try await web.evaluateJavaScript("JSON.stringify({paused:document.getElementById('player').paused,time:document.getElementById('player').currentTime,visibility:document.visibilityState})")
            print("STOCK_STATE",regular ? "regular":"prohibited",stage,state.rawValue,dom ?? "nil","mounted",web.window != nil)
        }
        func play() async throws {
            _ = try await web.callAsyncJavaScript("const a=document.getElementById('player');a.volume=0.001;await a.play();return true;",contentWorld:.page)
            for _ in 0..<500 {
                if (try? await web.evaluateJavaScript("(()=>{const a=document.getElementById('player');return !a.paused && a.readyState>=3 && a.currentTime>0.05})()")) as? Bool == true {return}
                try await Task.sleep(for:.milliseconds(20))
            }
            throw NSError(domain:"StockMedia.actual-playback-progress",code:1)
        }
        func pause() async {await withCheckedContinuation { r in web.pauseAllMediaPlayback {r.resume()} }}
        try await observe("initial")
        try await play();try await observe("played")
        await pause();try await observe("paused-mounted")
        window.contentView=NSView(frame:web.frame)
        try await observe("paused-detached")
        try await Task.sleep(for:.milliseconds(250));try await observe("paused-detached-later")
        await pause();try await observe("native-repause-detached")
        try await play();try await observe("played-detached")
        await pause();try await observe("paused-after-background-play")
        window.contentView=web
        try await observe("paused-remounted")
        try await Task.sleep(for:.milliseconds(250));try await observe("paused-remounted-later")
        await pause();try await observe("native-repause-remounted")
        print("STOCK_COMPLETE")
    }
}

"""Three provider/label substitutions; the original frame oracle is unchanged."""
def generate(source):
    replacements=[
        ('context: provider, ownerRevision: { ownerEpoch },\n                placement:',
         'context: provider, ownerRevision: { ownerEpoch },\n                capture: { [weak web] source,scope,rect,completion in\n                    guard let web else { return false }; return WKOldFrameProbe.capture(web,source,scope,rect,completion)\n                },\n                placement:'),
        ('OwnWindowFrameCapture.capture(source, scope, source.convert(source.bounds,to:nil))',
         'WKOldFrameProbe.capture(web, source, scope, source.convert(source.bounds,to:nil))'),
        ('"checks": checks, "failures": failures, "allRecordedFramesRetained":',
         '"checks": checks, "failures": failures, "captureProvider":"WKWebView.takeSnapshot", "allRecordedFramesRetained":'),
    ]
    for old,new in replacements:
        if source.count(old)!=1:raise ValueError('Original fixture changed; refusing ambiguous provider substitution')
        source=source.replace(old,new,1)
    return '// THROWAWAY GENERATED RESEARCH: original pixel/motion predicates unchanged.\n'+source


def generate_compositor(source, opacity_style="fading", placement_transaction="split", viewport_clip="view"):
    """Timing only; no geometry, ownership, opacity or scheduling changes."""
    replacements=[
        ('        guard let image else { return }\n        NSImage(cgImage:',
         '        guard let image else { return }\n        let renderBegan = CACurrentMediaTime()\n        defer { let renderEnded = CACurrentMediaTime(); print("RENDER_TRACE draw", renderBegan, renderEnded, (renderEnded-renderBegan)*1000) }\n        NSImage(cgImage:'),
        ('        let time = now()\n        var observed = scope',
         '        let time = now()\n        defer { let renderEnded = CACurrentMediaTime(); print("RENDER_TRACE receive", time, renderEnded, (renderEnded-time)*1000) }\n        var observed = scope'),
        ('        if web.frame.size != size { liveSizeChanges += 1; web.setFrameSize(size) }',
         '        if web.frame.size != size {\n            let renderBegan = CACurrentMediaTime()\n            defer { let renderEnded = CACurrentMediaTime(); print("RENDER_TRACE set-size", renderBegan, renderEnded, (renderEnded-renderBegan)*1000) }\n            liveSizeChanges += 1; web.setFrameSize(size)\n        }'),
        ('        let operation = revision\n        let scope = requiredScope ?? activeScope',
         '        let renderBegan = CACurrentMediaTime()\n        defer { let renderEnded = CACurrentMediaTime(); if renderEnded-renderBegan > 0.008 { print("RENDER_TRACE slow-place", renderBegan, renderEnded, (renderEnded-renderBegan)*1000) } }\n        let operation = revision\n        let scope = requiredScope ?? activeScope'),
    ]
    replacements.append(('        super.init()\n        clip.wantsLayer', '        super.init()\n        FrameRunLoopTrace.install()\n        clip.wantsLayer'))
    replacements.append(('        placement(rect)\n', '        placement(rect)\n        FrameRunLoopTrace.recordGeometry(clip, web, oldView)\n'))
    if opacity_style=='opaque':
        replacements.append(('        oldView.alphaValue = sample.oldOpacity\n','        oldView.alphaValue = 1\n'))
    elif opacity_style!='fading':raise ValueError('Unknown opacity style')
    assignment='        oldView.alphaValue = '+('1' if opacity_style=='opaque' else 'sample.oldOpacity')+'\n'
    replacements.append((assignment,'        let opacityBegan = CACurrentMediaTime()\n'+assignment+'        let opacityEnded = CACurrentMediaTime()\n        print("RENDER_TRACE alpha", opacityBegan, opacityEnded, (opacityEnded-opacityBegan)*1000)\n'))
    for old,new in replacements:
        if source.count(old)!=1:raise ValueError('Original compositor changed; refusing ambiguous instrumentation')
        source=source.replace(old,new,1)
    header=('// THROWAWAY GENERATED OPACITY: old-frame opacity assignment changed; original oracle unchanged.\n' if opacity_style=='opaque' else '// THROWAWAY GENERATED TIMING: native behavior and motion predicates unchanged.\n')
    if placement_transaction=='atomic':
        old='            if let old { oldView.setFrameOrigin(clip.convert(old.origin, from: nil)) }\n        }\n        guard authorized() else { return }'
        new='            if let old { oldView.setFrameOrigin(clip.convert(old.origin, from: nil)) }\n            guard authorized() else { return }\n            placement(rect)\n        }\n        guard authorized() else { return }'
        assert source.count(old)==1
        source=source.replace(old,new,1)
        old='        placement(rect)\n        FrameRunLoopTrace.recordGeometry(clip, web, oldView)\n'
        assert source.count(old)==1
        source=source.replace(old,'        FrameRunLoopTrace.recordGeometry(clip, web, oldView)\n',1)
        header='// THROWAWAY GENERATED TRANSACTION: placement shares geometry transaction; original oracle unchanged.\n'
    elif placement_transaction!='split':raise ValueError('Unknown placement transaction')
    if viewport_clip=='layer-mask':
        if opacity_style!='opaque' or placement_transaction!='atomic':raise ValueError('Mask probe requires opaque and atomic baseline')
        changes=[
            ('    private let oldView = FrameImageView()\n','    private let oldView = FrameImageView()\n    private let viewportMask = CALayer()\n'),
            ('    var viewportRect: CGRect { clip.convert(clip.bounds, to: nil) }','    var viewportRect: CGRect { clip.convert(viewportMask.frame, to: nil) }'),
            ('        clip.wantsLayer = true; clip.layer?.masksToBounds = true; clip.autoresizesSubviews = false\n','        clip.wantsLayer = true; clip.layer?.masksToBounds = true; clip.autoresizesSubviews = false\n        viewportMask.anchorPoint = .zero; viewportMask.backgroundColor = NSColor.white.cgColor\n        clip.layer?.mask = viewportMask\n'),
            ('        return context() == scope && ownerRevision() == epoch && web.superview === clip && clip.superview === root &&','        return clip.layer?.mask === viewportMask && context() == scope && ownerRevision() == epoch && web.superview === clip && clip.superview === root &&'),
            ('            guard revision == operation, web.superview === clip, clip.superview === root else { return false }','            guard revision == operation, clip.layer?.mask === viewportMask, web.superview === clip, clip.superview === root else { return false }'),
            ('            clip.frame = root.convert(rect, from: nil)\n            guard authorized() else { return }\n            setLiveSize(live.size)',
             '            let container = old.map { rect.union(live).union($0) } ?? rect\n            let containerFrame = root.convert(container, from: nil)\n            if clip.frame != containerFrame { clip.frame = containerFrame }\n            guard authorized() else { return }\n            viewportMask.frame = clip.convert(rect, from: nil)\n            guard authorized() else { return }\n            setLiveSize(live.size)'),
            ('            web.setFrameOrigin(clip.convert(live.origin, from: nil))','            let liveOrigin = clip.convert(live.origin, from: nil)\n            if web.frame.origin != liveOrigin { web.setFrameOrigin(liveOrigin) }'),
            ('            if let old { oldView.setFrameOrigin(clip.convert(old.origin, from: nil)) }','            if let old {\n                let oldOrigin = clip.convert(old.origin, from: nil)\n                if oldView.frame.origin != oldOrigin { oldView.setFrameOrigin(oldOrigin) }\n            }'),
        ]
        for old,new in changes:
            if source.count(old)!=1:raise ValueError('Ambiguous mask geometry substitution')
            source=source.replace(old,new,1)
        header='// THROWAWAY GENERATED MASK: fixed native viewport with owned layer mask; original oracle unchanged.\n'
    elif viewport_clip!='view':raise ValueError('Unknown viewport clip')
    return header+source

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


def generate_compositor(source, opacity_style="fading", placement_transaction="split"):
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
    return header+source

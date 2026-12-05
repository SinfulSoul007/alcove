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

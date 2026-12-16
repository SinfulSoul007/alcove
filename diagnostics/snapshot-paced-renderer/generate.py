"""Paced fixture: provider changes plus explicitly separate resource contract.
All original rendered-pixel and actual-motion predicates are retained verbatim.
"""
import importlib.util
from pathlib import Path
_path=Path(__file__).resolve().parents[1]/'wk-frame-research/generate.py'
_spec=importlib.util.spec_from_file_location('legacy_wk_fixture',_path)
_legacy=importlib.util.module_from_spec(_spec);_spec.loader.exec_module(_legacy)

def substitutions():
    return [
        ('compositorFrame = "compositor-frame"', 'compositorFrame = "snapshot-paced"'),
        ('WKOldFrameProbe.capture(web, source, scope, source.convert(source.bounds,to:nil))',
         'WKOldFrameProbe.capture(web, source, scope, web.convert(web.bounds,to:nil))'),
        ('    var fallback: Bool { compositor?.fallback ?? false }',
         '    var fallback: Bool { compositor?.fallback ?? false }\n    var boundedResources: Bool { compositor?.boundedResources ?? false }\n    var resourceMetrics: [String:Any] { compositor?.resourceMetrics ?? [:] }'),
        ('        var placementRecords: [String:[[String:Any]]] = [:]',
         '        var placementRecords: [String:[[String:Any]]] = [:]\n        var resourceRecords: [String:[String:Any]] = [:]'),
        ('                physicalRequests[name] = nativeMotion.physicalRequests; fallbacks[name] = nativeMotion.fallback',
         '                physicalRequests[name] = nativeMotion.physicalRequests; fallbacks[name] = nativeMotion.fallback\n                resourceRecords[name] = nativeMotion.resourceMetrics'),
        ('                          nativeMotion.physicalRequests == 1 && nativeMotion.liveSizeChanges == 1,\n                          "\\(name) uses one bounded frame and one live viewport resize without fallback")',
         '                          nativeMotion.boundedResources,\n                          "\\(name) obeys the snapshot-paced-v1 resource contract without fallback")'),
        ('"placements":placementRecords,"pattern": pattern',
         '"placements":placementRecords,"resourceContract":"snapshot-paced-v1","resourceMetrics":resourceRecords,"pattern": pattern'),
        ('Minimal public AppKit/WKWebView per-tick control versus one old rendered frame over the final-size live viewport.',
         'Throwaway public WKWebView whole-frame snapshot-paced renderer. Single physical request and max two application-owned images; live viewport resizes for each requested frame.'),
    ]

def generate(source):
    source=_legacy.generate(source)
    for old,new in substitutions():
        if source.count(old)!=1:raise ValueError('Ambiguous paced fixture substitution: '+repr(old))
        source=source.replace(old,new,1)
    return source

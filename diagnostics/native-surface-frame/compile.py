"""Compile/link a real pinned Chromium surface adapter. Never execute native code."""
import argparse,hashlib,json,subprocess
from pathlib import Path

def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()
def main():
 parser=argparse.ArgumentParser();parser.add_argument('--engine',type=Path,required=True);parser.add_argument('--output',type=Path,required=True);args=parser.parse_args()
 source=Path(__file__).resolve().parent
 repo=source.parents[1]
 # Source files live under diagnostics/native-surface-frame; SDK inputs must be
 # explicitly supplied from the already authenticated isolated engine workspace.
 header=args.engine/'references/ArdiaCore.h'
 framework=args.engine/'vendor/framework/Chromium Framework.framework'
 image=framework/'Versions/Current/Chromium Framework'
 tree=json.loads((args.engine/'references/vendor-tree.json').read_text())
 if tree['sha']!='4a1798f6c0b6fed46834c88ca51e9c8c278074c2' or tree.get('truncated') is not False:raise SystemExit('Wrong or truncated vendor source tree')
 expected_header=subprocess.check_output(['git','hash-object',str(header)],text=True).strip()
 entries=[x for x in tree['tree'] if x['path']=='engine/ardiacore/src/ardia/core/public/ArdiaCore.h']
 if len(entries)!=1 or entries[0]['sha']!=expected_header:raise SystemExit('Header does not match pinned tree')
 prior=json.loads((args.engine/'.build/compile-proof.json').read_text())
 image_key='vendor/framework/Chromium Framework.framework/Versions/Current/Chromium Framework'
 if prior['engineSource']!='4a1798f6c0b6fed46834c88ca51e9c8c278074c2' or prior['inputSHA256'][image_key]!=sha(image):raise SystemExit('Engine image differs from authenticated compile proof')
 output=args.output.resolve();output.mkdir(parents=True,exist_ok=False)
 includes=output/'include';includes.mkdir();(includes/'ArdiaCore.h').write_bytes(header.read_bytes())
 (includes/'module.modulemap').write_text('module ArdiaCore { header "ArdiaCore.h" export * }\n')
 sdk=Path('/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk')
 inputs=[source/'NativeSurfaceCapture.swift',source/'compile.py',repo/'diagnostics/sidebar-compositor-frame/TransitionState.swift',header,image]
 before={str(p):sha(p) for p in inputs}
 command=['xcrun','swiftc','-emit-library','-parse-as-library','-O','-warnings-as-errors','-swift-version','6','-strict-concurrency=complete','-sdk',str(sdk),'-target','arm64-apple-macosx14.0','-module-cache-path',str(output/'cache'),'-I',str(includes),'-F',str(framework.parent),'-framework','Chromium Framework','-framework','Cocoa',str(inputs[0]),str(inputs[2]),'-o',str(output/'libNativeSurfaceProbe.dylib')]
 result=subprocess.run(command,capture_output=True,text=True);(output/'compile.log').write_text(result.stdout+result.stderr)
 receipt=dict(engineSource='4a1798f6c0b6fed46834c88ca51e9c8c278074c2',headerGitBlob=expected_header,command=command,compilerExit=result.returncode,inputsSHA256=before,inputsUnchanged=all(sha(p)==before[str(p)] for p in inputs),nativeExecuted=False,engineExecuted=False,hostGUIExecuted=False,vendorSignaturesChanged=False,productionQualified=False)
 if result.returncode==0:
  receipt['binarySHA256']=sha(output/'libNativeSurfaceProbe.dylib');receipt['dependencies']=subprocess.check_output(['otool','-L',str(output/'libNativeSurfaceProbe.dylib')],text=True)
  if 'Chromium Framework.framework/Versions/158.0.8127.88/Chromium Framework' not in receipt['dependencies']:raise SystemExit('Wrong linked engine version')
 (output/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
 if result.returncode:print(result.stdout+result.stderr)
 print(json.dumps({k:receipt[k] for k in ['compilerExit','inputsUnchanged','engineExecuted','hostGUIExecuted','productionQualified']}))
 return result.returncode
if __name__=='__main__':raise SystemExit(main())

#!/usr/bin/env python3
#  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
#
#  This file is free software: you can redistribute it and/or modify it under the
#  terms of the GNU Lesser General Public License as published by the Free
#  Software Foundation, version 3 of the License.
#
#  It is distributed in the hope that it will be useful, but WITHOUT ANY
#  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
#  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
"""Build AnySeg for IsiX or OsiriX MD with its static MLX engine and isolated Metal library.
Based on the IsiX TotalSegmentator plugin build by Thales Matheus M Santos.
"""
from pathlib import Path
import argparse
import json
import plistlib
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
NAME = 'AnySeg'
SCHEME = 'IsiXAnySeg'  # the scheme xcodebuild makes for the package
MINIMUM_SYSTEM = '15.0'
METAL_BUNDLE = 'mlx-swift_Cmlx.bundle'
# The engine's objects, as xcodebuild leaves one per Swift package target in the products folder.
OBJECTS = ['AnySegEngine', 'MLX', 'Cmlx', 'Numerics', 'RealModule', 'ComplexModule', '_NumericsShims']


def run(command, cap, **options):
    print('$', ' '.join(map(str, command))[:240], flush=True)
    return subprocess.run(list(map(str, command)), check=True, timeout=cap, **options)


def fail(message):
    sys.exit(f'build.py: {message}')


def check_toolchain():
    version = subprocess.run(['xcrun', 'swiftc', '--version'], capture_output=True, text=True, timeout=60).stdout
    found = re.search(r'Swift version (\d+)\.(\d+)', version)
    if not found or (int(found.group(1)), int(found.group(2))) < (6, 3):
        fail(f'MLX needs Swift 6.3 or later; xcrun swiftc is: {version.splitlines()[0] if version else "missing"}')


def build_engine(configuration, build):
    """The engine's objects, modules and resource bundles, in <build>/engine/Products/<configuration>."""
    log = build / 'engine' / 'xcodebuild.log'
    log.parent.mkdir(parents=True, exist_ok=True)
    with open(log, 'w') as output:
        try:
            run(['xcodebuild', '-scheme', SCHEME, '-configuration', configuration,
                 '-destination', 'platform=macOS,arch=arm64', '-derivedDataPath', build / 'engine' / 'DerivedData',
                 '-skipPackagePluginValidation', '-skipMacroValidation',
                 # Keep FP32 products on newer GPUs without setting a process-wide MLX environment variable.
                 # The pinned Cmlx supplies its own stubs for these JIT kernels in this configuration.
                 'EXCLUDED_SOURCE_FILE_NAMES=*_nax.cpp',
                 'OTHER_CPLUSPLUSFLAGS=$(inherited) -DMLX_METAL_NO_NAX=1',
                 'MACOSX_DEPLOYMENT_TARGET=15.0', 'ONLY_ACTIVE_ARCH=YES', 'ARCHS=arm64',
                 f'SYMROOT={build / "engine" / "Products"}', f'OBJROOT={build / "engine" / "Intermediates"}', 'build'],
                3600, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT)
        except subprocess.CalledProcessError:
            tail = log.read_text(errors='replace').splitlines()[-30:]
            fail('xcodebuild failed; the end of ' + str(log) + ':\n' + '\n'.join(tail))
    products = build / 'engine' / 'Products' / configuration
    missing = [name for name in OBJECTS if not (products / f'{name}.o').exists()]
    if missing:
        fail(f'xcodebuild left no object for {", ".join(missing)} in {products}')
    for bundle in (METAL_BUNDLE,):
        if not (products / bundle).is_dir():
            fail(f'xcodebuild left no {bundle} in {products}')
    return products


class Target:
    def __init__(self, host, sdk):
        self.osirix = host == 'osirix'
        self.module = 'OsiriXAnySeg' if self.osirix else 'IsiXAnySeg'
        self.bundle = NAME + ('.osirixplugin' if self.osirix else '.isixplugin')
        self.framework = 'OsiriXAPI.framework' if self.osirix else 'IsiXPluginKit.framework'
        default_sdk = Path('/Applications/OsiriX MD.app/Contents/Frameworks') if self.osirix else ROOT / 'SDK'
        self.sdk = (sdk or default_sdk).resolve()
        self.sources = sorted((ROOT / 'Plugin' / 'Sources').glob('*.swift'))
        self.flags = ['-F', self.sdk, '-framework', Path(self.framework).stem]
        if self.osirix:
            folder = ROOT / 'Plugin' / 'OsiriX'
            self.sources += sorted(folder.glob('*.swift'))
            # The framework supplies declarations. OsiriX MD exports the actual host classes.
            self.flags += ['-D', 'OSIRIX', '-import-objc-header', folder / 'Bridging.h',
                           '-Xcc', '-Wno-deprecated-declarations', '-Xlinker', '-undefined',
                           '-Xlinker', 'dynamic_lookup']

    def validate(self, archs):
        framework = self.sdk / self.framework
        if not framework.is_dir():
            fail(f'no {self.framework} in {self.sdk}')
        if self.osirix:
            if not (framework / 'Headers' / 'PluginFilter.h').is_file():
                fail(f'no PluginFilter.h in {framework}/Headers')
        else:
            interfaces = framework / 'Modules' / 'IsiXPluginKit.swiftmodule'
            missing = [arch for arch in archs if not (interfaces / f'{arch}-apple-macos.swiftinterface').is_file()]
            if missing:
                fail(f'the IsiXPluginKit of {self.sdk} has no interface for {", ".join(missing)}')

    def info(self):
        info = plistlib.loads((ROOT / 'Plugin' / 'Info.plist').read_bytes())
        if self.osirix:
            info = {k: v for k, v in info.items() if not k.startswith('IsiX')}
            info.update(plistlib.loads((ROOT / 'Plugin' / 'OsiriX' / 'Info.plist').read_bytes()))
        elif not info['NSPrincipalClass'].startswith(self.module + '.'):
            fail(f'Info.plist must name a class of the module {self.module}')
        if info['CFBundleExecutable'] != self.module:
            fail(f'Info.plist must name the executable {self.module}')
        return info


def compile_plugin(configuration, target, products, build, staging, archs, debug):
    """The bundle's executable: the arm64 slice links the engine; an x86_64 slice, when asked for, is the same
    sources without it (AnySegTool.swift says what it does there). Returns, with
    `debug`, the dSYM swiftc made beside each slice: it holds the DWARF of the plug-in's objects, which swiftc
    deletes once it has linked, and of the engine's."""
    checkouts = build / 'engine' / 'DerivedData' / 'SourcePackages' / 'checkouts'
    maps = sorted((build / 'engine' / 'Intermediates' / 'GeneratedModuleMaps').glob('*.modulemap'))
    includes = [checkouts / 'mlx-swift' / 'Source' / 'Cmlx' / 'include',
                checkouts / 'swift-numerics' / 'Sources' / '_NumericsShims' / 'include']
    binary = staging / 'Contents' / 'MacOS' / target.module
    binary.parent.mkdir(parents=True)
    optimize = ['-O'] if configuration == 'Release' else ['-Onone']
    symbols = ['-g'] if debug or configuration != 'Release' else []
    slices = []
    for arch in archs:
        output = build / 'slices' / f'{target.module}-{arch}'
        if Path(f'{output}.dSYM').exists():
            shutil.rmtree(f'{output}.dSYM')
        output.parent.mkdir(parents=True, exist_ok=True)
        engine = []
        if arch == 'arm64':
            engine = ['-I', products, *(flag for folder in includes for flag in ('-Xcc', f'-I{folder}')),
                      *(flag for module_map in maps for flag in ('-Xcc', f'-fmodule-map-file={module_map}')),
                      '-lc++', '-framework', 'Metal', '-framework', 'Accelerate',
                      *(products / f'{name}.o' for name in OBJECTS)]
        run(['xcrun', 'swiftc', '-module-name', target.module, '-parse-as-library', '-swift-version', '6',
             '-target', f'{arch}-apple-macos{MINIMUM_SYSTEM}', *optimize, *symbols,
             *target.flags, '-framework', 'AppKit',
             '-Xlinker', '-bundle', '-Xlinker', '-dead_strip',
             '-Xlinker', '-exported_symbols_list', '-Xlinker', ROOT / 'Config' / 'Exports.exp',
             '-o', output, *target.sources, *engine], 1800)
        slices.append(output)
    run(['xcrun', 'lipo', '-create', *slices, '-output', binary], 300)
    dsyms = [Path(f'{path}.dSYM') for path in slices]
    if debug and not all(dsym.is_dir() for dsym in dsyms):
        fail(f'swiftc -g left no dSYM beside {[str(path) for path in slices]}')
    return dsyms if debug else []


def write_dsym(slices, folder, bundle, module):
    """The debug symbols of every slice, as <folder>/<bundle>.dSYM, outside the bundle: the dSYM of the first
    slice, its DWARF replaced by the DWARF of all of them."""
    target = Path(folder).resolve() / f'{bundle}.dSYM'
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        shutil.rmtree(target)
    shutil.copytree(slices[0], target)
    dwarf = target / 'Contents' / 'Resources' / 'DWARF'
    for item in dwarf.iterdir():
        item.unlink()
    parts = [next((dsym / 'Contents' / 'Resources' / 'DWARF').iterdir()) for dsym in slices]
    run(['xcrun', 'lipo', '-create', *parts, '-output', dwarf / module], 300)
    return target


def license_texts(build, resources):
    """The licence of the plug-in and of each component it carries, and a notice that lists them."""
    checkouts = build / 'engine' / 'DerivedData' / 'SourcePackages' / 'checkouts'
    texts = {
        'IsiX AnySeg/LICENSE.txt': ROOT / 'LICENSE',
        'IsiX AnySeg/COPYING.LESSER.txt': ROOT / 'COPYING.LESSER',
        'IsiX AnySeg/COPYING.txt': ROOT / 'COPYING',
        'MedSAM2/Apache-2.0.txt': ROOT / 'Apache-2.0.txt',
        'MedSAM2-Weights-NOTICE.txt': ROOT / 'MedSAM2-Weights-NOTICE.txt',
        'mlx-swift/LICENSE.txt': checkouts / 'mlx-swift' / 'LICENSE',
        'MLX/LICENSE.txt': checkouts / 'mlx-swift' / 'Source' / 'Cmlx' / 'mlx' / 'LICENSE',
        'swift-numerics/LICENSE.txt': checkouts / 'swift-numerics' / 'LICENSE.txt',
    }
    folder = resources / 'Licenses'
    for name, source in texts.items():
        if not source.is_file():
            fail(f'the licence text {source} is missing')
        target = folder / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
    shutil.copyfile(ROOT / 'NOTICE', folder / 'NOTICE.txt')


def assemble(target, products, staging, build):
    contents = staging / 'Contents'
    (contents / 'Info.plist').write_bytes(plistlib.dumps(target.info()))
    resources = contents / 'Resources'
    resources.mkdir()
    if target.osirix:
        run(['sips', '-s', 'format', 'png', ROOT / 'Plugin' / 'OsiriX' / 'AnySegToolbar.svg',
             '--out', resources / target.info()['ToolbarIcon']], 60)
    # MLX looks for its library where the plug-in points it (GPU.metallib), not in a bundle of its own: a
    # mlx-swift_Cmlx.bundle in the plug-in could be found by another plug-in's MLX, or another's by this one.
    shutil.copyfile(products / METAL_BUNDLE / 'Contents' / 'Resources' / 'default.metallib', resources / 'mlx.metallib')
    for item in (ROOT / 'Plugin' / 'Resources').iterdir():
        if item.is_dir():
            shutil.copytree(item, resources / item.name)
    license_texts(build, resources)


def check_osirix_symbols(binary, arch, sdk):
    # A standalone SDK has headers only. When building against an installation,
    # also check that the host provides every symbol left for dynamic lookup.
    executable = sdk.parent / 'MacOS' / 'OsiriX MD'
    if not executable.is_file():
        return
    imports = subprocess.check_output(['nm', '-arch', arch, '-um', binary], text=True, timeout=60)
    required = set(re.findall(r'(\S+) \(dynamically looked up\)', imports))
    exports = subprocess.check_output(['nm', '-arch', arch, '-gjU', executable], text=True, timeout=60)
    missing = required.difference(exports.splitlines())
    if missing:
        fail(f'OsiriX MD does not export {sorted(missing)} for {arch}')


def check(bundle, archs, target):
    """Check host linkage, architecture, symbol isolation and the final signature."""
    host_link = ('@executable_path/../Frameworks/' if target.osirix else '@rpath/') + target.framework + '/'
    binary = bundle / 'Contents' / 'MacOS' / target.module
    found = subprocess.run(['lipo', '-archs', binary], capture_output=True, text=True, timeout=60).stdout.split()
    if sorted(found) != sorted(archs):
        fail(f'the executable is {found}, not {archs}')
    for arch in archs:
        linked = subprocess.run(['otool', '-arch', arch, '-L', binary], capture_output=True, text=True,
                                timeout=60).stdout.splitlines()[1:]
        foreign = [line.strip() for line in linked
                   if not line.strip().startswith(('/usr/lib/', '/System/Library/', host_link))]
        if foreign:
            fail(f'the {arch} slice links unexpected libraries: {foreign}')
        if not any(host_link in line for line in linked):
            fail(f'the {arch} slice does not link {target.framework}')
        if target.osirix:
            check_osirix_symbols(binary, arch, target.sdk)
        exported = subprocess.run(['nm', '-arch', arch, '-gU', binary], capture_output=True, text=True,
                                  timeout=120).stdout.split('\n')
        exported = [line for line in exported if line.strip() and not line.split()[-1].startswith('__mh_')]
        if exported:
            fail(f'the {arch} slice exports {len(exported)} symbols, for example {exported[:3]}')
    if list(bundle.rglob('*.framework')):
        fail('the bundle carries a framework')
    run(['codesign', '--verify', '--strict', '--deep', bundle], 300)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--configuration', choices=['Release', 'Debug'], default='Release')
    parser.add_argument('--host', choices=['isix', 'osirix'], default='isix')
    parser.add_argument('--sdk', type=Path, help='folder containing IsiXPluginKit.framework or OsiriXAPI.framework')
    parser.add_argument('--arch', choices=['arm64', 'universal'], default='arm64',
                        help='universal adds an x86_64 slice without the engine')
    parser.add_argument('--output', type=Path, default=ROOT / 'build' / 'Products')
    parser.add_argument('--build-dir', type=Path, default=ROOT / 'build', help='the engine\'s build and the staging')
    parser.add_argument('--sign', default='-', help='a signing identity; ad hoc by default')
    parser.add_argument('--dsyms', type=Path, metavar='FOLDER', help='write the debug symbols there')
    args = parser.parse_args()
    target = Target(args.host, args.sdk)
    archs = ['arm64', 'x86_64'] if args.arch == 'universal' else ['arm64']
    target.validate(archs)
    check_toolchain()
    build = args.build_dir.resolve()
    products = build_engine(args.configuration, build)
    staging = build / 'staging' / target.bundle
    if staging.exists():
        shutil.rmtree(staging)
    slice_dsyms = compile_plugin(args.configuration, target, products, build, staging, archs,
                                 debug=bool(args.dsyms))
    if args.dsyms:
        write_dsym(slice_dsyms, args.dsyms, target.bundle, target.module)
    assemble(target, products, staging, build)
    run(['codesign', '--force', '--sign', args.sign, '--options', 'runtime', '--timestamp=none' if args.sign == '-' else '--timestamp', staging], 300)
    check(staging, archs, target)
    output = args.output.resolve() / target.bundle
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        shutil.rmtree(output)
    shutil.copytree(staging, output, symlinks=True)
    size = sum(path.stat().st_size for path in output.rglob('*') if path.is_file())
    print(json.dumps({'bundle': str(output), 'bytes': size,
                      'executableBytes': (output / 'Contents' / 'MacOS' / target.module).stat().st_size}, indent=1))


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Build a sibling terminal with the local jterm_core, keeping its release pins.

    utils/terminal-dev.py forge build --offline
    utils/terminal-dev.py forge launch /path/to/project
    utils/terminal-dev.py forge bundle
    utils/terminal-dev.py aether test vim9_workbench

Launch uses the debug binary from the build step and this JVide checkout.
Cargo targets are reused under XDG_CACHE_HOME/jvide/terminal-dev/<host>
unless CARGO_TARGET_DIR is set. No user configuration is installed.
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HOSTS = ('anvil', 'forge', 'ember', 'frost', 'aether')
SKIP = {'.git', 'target', 'node_modules', '.venv', '__pycache__'}
ROOT = Path(__file__).resolve().parents[1]


def mirror(source, destination):
    """Isolate Cargo-generated files while compiling the working source."""
    destination.mkdir()
    for item in source.iterdir():
        if item.name in SKIP:
            continue
        target = destination / item.name
        if item.is_dir() and not item.is_symlink():
            mirror(item, target)
        elif item.name in ('Cargo.toml', 'Cargo.lock'):
            shutil.copy2(item, target)
        else:
            target.symlink_to(item, target_is_directory=item.is_dir())


def build(host, args, env):
    try:
        import tomllib
    except ModuleNotFoundError:  # Python 3.10
        import toml as tomllib

    core = ROOT.parent / 'jterm_core'
    with tempfile.TemporaryDirectory(prefix='jvide-terminal-dev-') as temporary:
        overlay = Path(temporary) / host
        mirror(ROOT.parent / host, overlay)
        project = overlay / 'src-tauri' if host == 'aether' else overlay
        manifest = project / 'Cargo.toml'
        lock = tomllib.loads((project / 'Cargo.lock').read_text())
        # Resolve the URL actually pinned by this checkout, including Aether's
        # suffix-free spelling. Also patch direct dependencies of subcrates.
        url = next(p['source'].split('?', 1)[0].removeprefix('git+')
                   for p in lock['package'] if p['name'] == 'jterm_core')
        packages = {'jterm_core': core}
        for package in lock['package']:
            name = package['name']
            path = core / 'crates' / name
            if package.get('source', '').startswith('git+' + url + '?') and (path / 'Cargo.toml').is_file():
                packages[name] = path
        with manifest.open('a') as out:
            print(f'\n[patch.{json.dumps(url)}]', file=out)
            for name, path in packages.items():
                print(json.dumps(name), '= { path =', json.dumps(str(path)), '}', file=out)
        command = ['cargo', 'metadata', '--format-version', '1']
        if '--offline' in args:
            command.append('--offline')
        metadata = subprocess.run(command, cwd=project, env=env, stdout=subprocess.PIPE, check=False)
        if metadata.returncode:
            return metadata.returncode
        resolved = json.loads(metadata.stdout)['packages']
        local = {p['name']: Path(p['manifest_path']).parent.resolve()
                 for p in resolved if p['name'] in packages}
        if local != {name: path.resolve() for name, path in packages.items()} or any(
                p['name'] in packages and p['source'] is not None for p in resolved):
            raise RuntimeError('Cargo did not resolve the local terminal core')
        return subprocess.run(['cargo', *args], cwd=project, env=env, check=False).returncode


def bundle(host, env):
    """Build the local family graph with the shared runner and activate atomically."""
    family = ROOT.parent
    runner = family / 'jterm_core/scripts/family-cargo.py'
    base = ROOT / 'target/terminals' / host
    base.mkdir(mode=0o700, parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix='local-', dir=base))
    current = base / 'current'
    link = base / ('.' + stage.name)

    def compile_one(project, executable, name, flags=(), **overrides):
        evidence = stage / ('receipt-' + project)
        evidence.mkdir()
        receipt = evidence / 'build.json'
        subprocess.run([sys.executable, str(runner), '--candidate-receipt', str(receipt),
                        project, 'build', '--release', '--bin', executable, *flags],
                       env={**env, **overrides}, check=True)
        build_info = json.loads(receipt.read_text())
        if build_info['result'] != 'passed':
            raise RuntimeError('The host build failed')
        artifact = build_info['binaries'][executable]
        dest = stage / name
        shutil.copy2(artifact['path'], dest)
        if hashlib.sha256(dest.read_bytes()).hexdigest() != artifact['sha256']:
            raise RuntimeError('The staged executable changed during the build')

    try:
        if host == 'aether':
            target = Path(env['CARGO_TARGET_DIR'])
            config = subprocess.check_output(
                ['node', str(family / 'aether/scripts/bundle-frontend.mjs'), str(target / 'aether-frontend')],
                cwd=family / 'aether', env=env, text=True).strip()
            compile_one(host, 'tauri-terminal-lab', 'aether', TAURI_CONFIG=config)
            triple = subprocess.check_output(['rustc', '--print', 'host-tuple'], text=True).strip()
            compile_one('aether-bridge', 'aether-terminal-host', 'aether-terminal-host',
                        ['--target', triple], RUSTFLAGS=env.get('RUSTFLAGS', '') + ' -C target-feature=+crt-static')
        else:
            compile_one(host, host, host)
        link.symlink_to(stage.name, target_is_directory=True)
        os.replace(link, current)
    except BaseException:
        link.unlink(missing_ok=True)
        if current.resolve() != stage:
            shutil.rmtree(stage)
        raise
    print(f'Local {host} ready at {current / host}')
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('host', choices=HOSTS)
    parser.add_argument('args', nargs=argparse.REMAINDER)
    options = parser.parse_args()
    env = dict(os.environ)
    cache = Path(env.get('XDG_CACHE_HOME') or Path.home() / '.cache')
    target = Path(env.get('CARGO_TARGET_DIR') or cache / 'jvide' / 'terminal-dev' / options.host).resolve()
    if options.args[:1] == ['launch']:
        name = 'tauri-terminal-lab' if options.host == 'aether' else options.host
        binary = target / 'debug' / name
        if not binary.is_file():
            parser.error(f'Build first with {parser.prog} {options.host} build')
        # Keep the caller's cwd and pass the file name as data, even when the
        # checkout path contains spaces, quotes or a Vim command separator.
        env['JTERM_VIM9_VIMRC'] = str(ROOT / '.vimrc')
        os.execve(binary, [str(binary), *options.args[1:]], env)
    env['CARGO_TARGET_DIR'] = str(target)
    print('Local terminal target', target, flush=True)
    if options.args == ['bundle']:
        return bundle(options.host, env)
    return build(options.host, options.args or ['build'], env)


if __name__ == '__main__':
    raise SystemExit(main())

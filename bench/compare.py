#!/usr/bin/env python3
"""Compare checked select/replace/undo commands in two isolated editor processes."""
import argparse
import json
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
METRICS = ('select', 'edit', 'undo', 'total')


def fixtures(root, runs):
    (root / 'files').mkdir()
    texts = {}
    for name, lines, step in [('small', 200, 10), ('sparse', 20000, 500), ('dense', 1000, 1)]:
        texts[name] = '\n'.join(
            ('targetId' if n % step == 0 else 'flavour') + f' = {n}  # 中文😀'
            for n in range(lines))
    texts['long'] = 'targetId ' + '中' * 50000 + ' ' + 'targetId ' * 999
    cases = []
    for name, text in texts.items():
        (root / 'files' / f'{name}.txt').write_text(text, encoding='utf-8')
        cases.append(dict(name=name, runs=runs, count=text.count('targetId'),
                          lines=text.count('\n') + 1, bytes=len(text.encode())))
    (root / 'cases.json').write_text(json.dumps(cases))
    return cases, texts


def code_command(root):
    ext = root / 'extension'
    ext.mkdir()
    shutil.copyfile(HERE / 'vscode.cjs', ext / 'runner.cjs')
    (ext / 'package.json').write_text(json.dumps({
        'name': 'local-edit-comparison', 'version': '0.0.1', 'publisher': 'local',
        'engines': {'vscode': '^1.90.0'}, 'main': './runner.cjs', 'activationEvents': [],
    }))
    user = root / 'profile' / 'User'
    user.mkdir(parents=True)
    (user / 'settings.json').write_text(json.dumps({
        'telemetry.telemetryLevel': 'off', 'extensions.autoUpdate': False,
        'extensions.autoCheckUpdates': False, 'update.mode': 'none', 'git.enabled': False,
        'editor.minimap.enabled': False, 'workbench.startupEditor': 'none',
        'workbench.enableExperiments': False, 'files.hotExit': 'off', 'files.autoSave': 'off',
    }))
    return ['code', f'--user-data-dir={user.parent}', f'--extensions-dir={root / "empty"}',
            '--disable-extensions', '--disable-gpu', '--disable-telemetry', '--skip-welcome',
            '--skip-release-notes', '--disable-updates', '--new-window',
            f'--extensionDevelopmentPath={ext}', f'--extensionTestsPath={ext / "runner.cjs"}',
            '--wait']


def vim_command(vimrc='NONE'):
    setup = ('let g:simpleplug_auto_install=0 | let g:vimrc_simpleplug_auto_bootstrap=0 | '
             'let g:simplecc_auto_start=0 | let g:simplecc_auto_install=0')
    return ['xterm', '-fa', 'monospace', '-geometry', '136x44', '-e', 'vim',
            '--cmd', setup, '-N', '-u', str(vimrc), '-n', '-i', 'NONE', '-S', str(HERE / 'commands.vim')]


def measure(root, editor, command, cases, texts):
    print(f'Running {editor}...', flush=True)
    output = root / (editor + '.jsonl')
    env = dict(os.environ, XDG_STATE_HOME=str(root / 'state'), VIMRC_SKIP_UPDATE_CHECK='1',
               SIMPLEMULTI_BENCH_OUTPUT=str(output))
    env.pop('VSCODE_IPC_HOOK_CLI', None)
    result = subprocess.run(['xvfb-run', '-a', *command], cwd=root, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=120 + 10 * cases[0]['runs'])
    records = [json.loads(line) for line in output.read_text().splitlines()] if output.exists() else []
    if result.returncode or not records or not records[-1].get('done'):
        raise RuntimeError(f'{editor}: {records[-1:]}\n{result.stdout.decode(errors="replace")[-1500:]}')
    version = records.pop()['version']
    summaries = {}
    for test in cases:
        name = test['name']
        samples = [row for row in records if row['name'] == name]
        if [row['trial'] for row in samples] != list(range(test['runs'])):
            raise RuntimeError(f'{editor}: missing samples for {name}')
        if (root / 'files' / f'{name}.txt').read_bytes() != texts[name].encode():
            raise RuntimeError(f'{editor}: changed file {name}')
        summaries[name] = {key: median(row[key] for row in samples) for key in METRICS}
    return dict(version=version, medians_ms=summaries, samples_ms=records)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runs', type=int, default=15, help='measured runs after three warmups')
    parser.add_argument('--vimrc', type=Path, help='also run Vim with this trusted configuration')
    parser.add_argument('--json', type=Path, help='save samples to a new file')
    args = parser.parse_args()
    if args.runs < 1:
        parser.error('--runs must be positive')
    if args.vimrc and not args.vimrc.is_file():
        parser.error('--vimrc must be a readable configuration file')
    if args.json and args.json.exists():
        parser.error('choose a new output file')
    for tool in ('xvfb-run', 'xauth', 'xterm', 'vim', 'code'):
        if not shutil.which(tool):
            parser.error(f'{tool} is required')
    with tempfile.TemporaryDirectory(prefix='simplemulti-') as tmp:
        root = Path(tmp)
        cases, texts = fixtures(root, args.runs)
        commands = {'code': code_command(root), 'vim': vim_command()}
        if args.vimrc:
            commands['configured'] = vim_command(args.vimrc.resolve())
        results = {name: measure(root, name, cmd, cases, texts) for name, cmd in commands.items()}
    if args.json:
        with args.json.open('x', encoding='utf-8') as output:
            json.dump(dict(cases=cases, results=results), output, ensure_ascii=False, indent=2)
    print(f'{"case":<10}{"editor":<12}{"select":>10}{"edit":>10}{"undo":>10}{"total ms":>11}')
    for test in cases:
        for editor, result in results.items():
            row = result['medians_ms'][test['name']]
            print(f'{test["name"]:<10}{editor:<12}' + ''.join(f'{row[key]:10.2f}' for key in METRICS))


if __name__ == '__main__':
    main()

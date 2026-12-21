"""Drive the real inventory with a private PATH. No real agent tools or mail."""
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

PROBE = Path(__file__).resolve().parents[2] / 'skills/pr-shepherd/scripts/live-agents.py'
ORCA = 'orca-ide' if sys.platform.startswith('linux') else 'orca'


def terminal(address, cwd, agent='omp', **extra):
    return dict({'address': address, 'cwd': str(cwd), 'agent': agent, 'state': 'live',
                 'status': 'working', 'where': cwd.name + ' / 1'}, **extra)


def conversation(root, pane, **extra):
    return dict({'worktreeId': 'repo::' + str(root), 'paneKey': pane, 'kind': 'terminal',
                 'orcaSessionId': None, 'agent': 'codex', 'state': 'working',
                 'lastAssistantMessage': 'PRIVATE reply', 'title': 'PRIVATE task'}, **extra)


class InventoryTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix='live-agents-')
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.main = self.home / 'app'
        self.linked = self.main / 'linked worktree'
        self.stale = self.home / 'leftover'
        for root in (self.main, self.linked, self.stale):
            root.mkdir()
        self.env = dict(PATH=str(self.home), HOME=str(self.home), GIT_CONFIG_NOSYSTEM='1',
                        GIT_CONFIG_GLOBAL=os.devnull, ORCA_ENVIRONMENT='remote')
        (self.home / 'python3').symlink_to(sys.executable)
        self.git(self.main, self.linked, self.stale)

    def tool(self, name, code):
        path = self.home / name
        path.write_text('#!/usr/bin/env python3\nimport sys, time, json\nargs = sys.argv[1:]\n' + code)
        path.chmod(0o755)

    def git(self, *roots, tail=b''):
        records = b''.join(os.fsencode(f'worktree {root}\0HEAD {"0" * 40}\0detached\0\0') for root in roots)
        self.tool('git', f"assert args == ['-C', {str(self.main)!r}, 'worktree', 'list', '--porcelain', '-z']\n"
                         f'sys.stdout.buffer.write({records + tail!r})')

    def herdr(self, *rows, **extra):
        data = dict(terminals=rows, hidden_finished=0, **extra)
        self.tool('herdr-core', "assert args == ['ls', '--json']\n" + f'print({json.dumps(data)!r})')

    def orca(self, by_root, name=ORCA):
        responses = {str(root): result for root, result in by_root.items()}
        self.tool(name, f"""
assert args[:5] == ['agent', 'list', '--environment', 'local', '--worktree']
assert args[5].startswith('path:/') and args[6:] == ['--json']
result = {responses!r}.get(args[5][5:], {{'agents': [], 'truncated': False}})
if result == 'timeout':
    time.sleep(30)
if result == 'failed':
    sys.exit('PRIVATE error')
print(json.dumps({{'ok': True, 'result': result}}))
""")

    def probe(self, claude=None):
        cmd = [sys.executable, '-B', str(PROBE), '--repo', str(self.main)]
        if claude is not None:
            cmd.append('--claude')
            if not isinstance(claude, str):
                claude = json.dumps(claude)
        result = subprocess.run(cmd, cwd=self.home, env=self.env, input=claude, text=True,
                                capture_output=True, timeout=12)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, '')
        self.assertNotIn('PRIVATE', result.stdout)
        return json.loads(result.stdout)

    def test_one_repo_multiple_harnesses(self):
        alias = self.home / 'alias'
        alias.symlink_to(self.main)
        self.env['HC_TERMINAL_ID'] = 't52'
        self.herdr(terminal('t5b', alias / 'src', 'codex', prompt='PRIVATE'),
                   terminal('t52', self.main), terminal('t53', self.linked / 'lib', status='done'),
                   terminal('t54', self.main, 'omp'), terminal('t55', self.home / 'app-PRIVATE'),
                   terminal('remote:t5b', self.stale), terminal('t57', self.stale, state='finished'),
                   {k: v for k, v in terminal('t58', self.stale, 'zsh').items() if k != 'status'})
        self.orca({self.linked: {'agents': [conversation(self.linked, 'tab:a'),
                                           conversation(self.linked, 'tab:b', state='waiting', agent=None),
                                           conversation(self.linked, 'tab:c', state='blocked', kind='chat',
                                                        orcaSessionId='chat')], 'truncated': False}})
        report = self.probe({'agents': [{'id': 'one', 'cwd': str(self.main), 'summary': 'PRIVATE'},
                                        {'id': 'two', 'cwd': str(self.main / 'src')},
                                        {'id': 'PRIVATE', 'cwd': str(self.home / 'app2')}],
                             'truncated': False, 'self_id': 'two'})
        self.assertEqual(report['sources'], dict.fromkeys(('git', 'herdr', 'orca', 'claude'), 'ok'))
        self.assertCountEqual([(p['id'], p['agent'], p['self']) for p in report['agents']],
                              [('one', 'claude', False), ('two', 'claude', True), ('t5b', 'codex', False),
                               ('t52', 'omp', True), ('t53', 'omp', False), ('t54', 'omp', False),
                               (None, 'codex', False), (None, 'unknown', False), ('chat', 'codex', False)])
        self.assertCountEqual([p['pane'] for p in report['agents'] if p['source'] == 'orca'],
                              ['tab:a', 'tab:b', 'tab:c'])
        self.assertEqual(next(p['worktree'] for p in report['agents'] if p['id'] == 't53'), str(self.linked))
        self.assertEqual(report['uncertain'], [])
        self.assertEqual({t['path']: t['state'] for t in report['worktrees']},
                         {str(self.main): 'live', str(self.linked): 'live', str(self.stale): 'stale'})

    def test_only_the_local_orca_terminal_matches_self(self):
        self.env['ORCA_PANE_KEY'] = 'tab:a'
        self.orca({self.main: {'agents': [
            conversation(self.main, 'tab:a'),
            conversation(self.main, 'tab:b', hostId='local', orcaSessionId='tab:a'),
            conversation(self.main, 'tab:a', kind='chat', orcaSessionId='chat'),
            conversation(self.main, 'tab:a', hostId='ssh:host', orcaSessionId='PRIVATE'),
            conversation(self.home, 'tab:a', orcaSessionId='PRIVATE'),
        ], 'truncated': False}})
        report = self.probe()
        self.assertEqual(report['unknown']['orca'], 'malformed')
        self.assertCountEqual([(p['pane'], p['kind'], p['self']) for p in report['agents']],
                              [('tab:a', 'terminal', True), ('tab:b', 'terminal', False),
                               ('tab:a', 'chat', False)])

    def test_bare_repository_is_not_a_checkout(self):
        bare = self.home / 'PRIVATE.git'
        self.git(self.main, tail=os.fsencode(f'worktree {bare}\0bare\0\0'))
        self.herdr(terminal('t1', bare))
        report = self.probe()
        self.assertEqual(report['sources']['git'], 'ok')
        self.assertEqual(report['agents'], [])
        self.assertEqual(report['worktrees'], [{'path': str(self.main), 'state': 'stale'}])

    def test_missing_tools_and_unsupplied_are_not_empty_rosters(self):
        (self.home / 'git').unlink()
        (self.home / 'git').symlink_to(shutil.which('git'))
        subprocess.run(['git', 'init', '-q'], cwd=self.main, env=self.env, check=True)
        report = self.probe()
        self.assertEqual(report['sources'], {'git': 'ok', 'herdr': 'unknown', 'orca': 'unknown', 'claude': 'unknown'})
        self.assertEqual(report['worktrees'], [{'path': str(self.main), 'state': 'stale'}])
        self.assertEqual(self.probe([])['sources']['claude'], 'ok')
        self.assertEqual(self.probe([{'id': 'peer', 'cwd': str(self.main)}])['agents'][0]['self'], False)

    def test_workspace_hint_and_sleep_are_not_path_or_liveness_proof(self):
        self.herdr(terminal('t9', self.home / 'PRIVATE', where='app / 7'))
        self.orca({self.stale: {'agents': [conversation(self.stale, 'tab:a', state='done')], 'truncated': False}})
        report = self.probe()
        self.assertEqual(report['agents'], [])
        self.assertCountEqual([p['reason'] for p in report['uncertain']], ['workspace hint only', 'done or asleep'])
        self.assertTrue(all(t['state'] == 'stale' for t in report['worktrees']))

    def test_partial_sources_keep_verified_rows_and_reject_foreign_paths(self):
        self.git(self.main, self.linked, tail=b'worktree /PRIVATE')
        self.herdr(terminal('t1', self.main), truncated=True)
        self.orca({self.main: {'agents': [conversation(self.main, 'ok')], 'truncated': True},
                   self.linked: {'agents': [conversation(self.home, 'PRIVATE'),
                                            conversation(self.linked, 'PRIVATE', hostId='ssh:host')],
                                 'truncated': False}})
        report = self.probe({'agents': [{'id': 'known', 'cwd': str(self.main)}], 'truncated': True})
        self.assertEqual(set(report['sources'].values()), {'unknown'})
        self.assertCountEqual([p['id'] for p in report['agents']], ['t1', 'known', None])
        self.assertEqual(report['worktrees'][0]['state'], 'live')

    def test_malformed_rows_do_not_hide_other_agents(self):
        self.git(self.main, tail=b'bad\0\0')
        self.herdr(None, {}, terminal('t11', self.main, status=None), terminal('t12', self.main))
        self.orca({self.main: {'agents': [{}, conversation(self.main, 'bad', state=[]),
                                          conversation(self.main, 'ok')], 'truncated': False}})
        report = self.probe([{'id': 'PRIVATE', 'cwd': 'relative'}, {'id': 'a', 'cwd': str(self.main)}])
        self.assertEqual(set(report['sources'].values()), {'unknown'})
        self.assertCountEqual([p['id'] for p in report['agents']], ['a', 't12', None])
        self.assertCountEqual([p['source'] for p in report['uncertain']], ['herdr', 'orca'])

    def test_malformed_empty_and_failed_listings(self):
        self.tool('git', 'sys.exit("PRIVATE")')
        self.tool('herdr-core', 'print("not JSON")')
        self.orca({self.main: {'agents': None}})
        self.assertEqual(set(self.probe('')['sources'].values()), {'unknown'})
        self.tool('herdr-core', 'print(\'{"terminals": {}}\')')
        self.orca({self.main: 'failed'})
        report = self.probe([{'id': 'known', 'cwd': str(self.main)}])
        self.assertEqual(report['unknown'], {'git': 'failed', 'herdr': 'malformed', 'orca': 'failed'})
        self.assertEqual(report['agents'][0]['id'], 'known')
        self.tool('herdr-core', '')
        self.assertEqual(self.probe('null')['sources']['herdr'], 'unknown')

    def test_incomplete_orca_coverage_and_invalid_envelopes(self):
        self.env['ORCA_PANE_KEY'] = 'a'
        self.orca({self.main: {'agents': [conversation(self.main, 'a')], 'truncated': False,
                               'hostScope': {'hostIds': [], 'omittedHostIds': ['local']}}})
        report = self.probe()
        self.assertEqual(report['unknown']['orca'], 'incomplete')
        self.assertEqual(report['agents'][0]['pane'], 'a')
        self.assertFalse(report['agents'][0]['self'])
        self.orca({self.main: {'agents': [conversation(self.main, 'b', kind='invalid')]}})
        self.assertEqual(self.probe()['sources']['orca'], 'unknown')
        self.tool(ORCA, """print('{"ok":false,"error":"PRIVATE"}')""")
        self.assertEqual(self.probe()['unknown']['orca'], 'failed')

    def test_bad_terminal_metadata_keeps_possible_peers(self):
        self.herdr(dict(terminal('t7', self.main), cwd=None),
                   terminal('t8', self.main, state='unexpected'), terminal('?', self.main))
        report = self.probe()
        self.assertEqual(report['sources']['herdr'], 'unknown')
        self.assertEqual(report['agents'], [])
        self.assertEqual([p['id'] for p in report['uncertain']], ['t7'])

    def test_executable_selection_and_no_fallback(self):
        self.env['ORCA_DEV_REPO_ROOT'] = str(self.home)
        self.orca({self.main: {'agents': [conversation(self.main, 'dev')], 'truncated': False}}, 'orca-dev')
        self.assertEqual(self.probe()['agents'][0]['pane'], 'dev')
        self.env['ORCA_CLI_COMMAND'] = str(self.home / 'chosen cli')
        self.orca({self.main: {'agents': [conversation(self.main, 'chosen')], 'truncated': False}}, 'chosen cli')
        self.assertEqual(self.probe()['agents'][0]['pane'], 'chosen')
        self.env['ORCA_CLI_COMMAND'] = 'not-installed'
        self.assertEqual(self.probe()['sources']['orca'], 'unknown')
        self.tool('herdr-core', '')
        (self.home / 'herdr-core').chmod(0o600)
        self.assertEqual(self.probe()['unknown']['herdr'], 'failed')

    def test_linux_never_selects_the_screen_reader(self):
        # Exercise resolution only: never launch a candidate, even on regression.
        select_cli = runpy.run_path(str(PROBE))['orca_cli']
        with patch.object(sys, 'platform', 'linux'), patch.dict(os.environ, self.env, clear=True):
            self.tool('orca', '')
            self.assertIsNone(select_cli())
            self.tool('orca-ide', '')
            self.assertEqual(select_cli(), str(self.home / 'orca-ide'))
            with patch('os.path.realpath', return_value='/usr/bin/orca'):
                self.assertIsNone(select_cli())  # orca-ide symlinked to the screen reader

    def test_git_and_herdr_timeouts_keep_flushed_evidence(self):
        self.git(self.linked)
        self.herdr(terminal('t1', self.linked))
        for name in ('git', 'herdr-core'):
            with (self.home / name).open('a') as tool:
                tool.write('\nsys.stdout.flush()\ntime.sleep(30)\n')
        report = self.probe([{'id': 'known', 'cwd': str(self.main)}])
        self.assertEqual(report['unknown']['git'], 'timeout')
        self.assertEqual(report['unknown']['herdr'], 'timeout')
        self.assertCountEqual([p['id'] for p in report['agents']], ['known', 't1'])
        self.assertEqual(report['worktrees'], [{'path': str(self.linked), 'state': 'live'}])

    def test_timeouts_are_bounded_across_worktrees(self):
        self.herdr(terminal('t2', self.main))
        self.git(self.main, self.linked, self.stale, self.home / 'z')
        self.orca({self.main: {'agents': [conversation(self.main, 'before')], 'truncated': False},
                   self.linked: 'timeout', self.stale: 'timeout', self.home / 'z': 'timeout'})
        report = self.probe()
        self.assertEqual(report['unknown']['orca'], 'timeout')
        self.assertCountEqual([p['source'] for p in report['agents']], ['orca', 'herdr'])


if __name__ == '__main__':
    unittest.main()

#!/usr/bin/env python3
"""Read-only local observations, not checkout ownership or permission to clean up."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time


def text(value):
    if not isinstance(value, str) or not value.strip() or not value.isprintable():
        raise ValueError
    return value


def directory(value):
    if not isinstance(value, str) or not os.path.isabs(value) or '\0' in value:
        raise ValueError
    return os.path.realpath(value)


def orca_cli():
    if 'ORCA_CLI_COMMAND' in os.environ:
        name = os.environ['ORCA_CLI_COMMAND']
    elif os.getenv('ORCA_DEV_REPO_ROOT'):
        name = 'orca-dev'
    else:
        name = 'orca-ide' if sys.platform.startswith('linux') else 'orca'
    cli = shutil.which(name)
    # Never fall through to the GNOME screen reader, even via a symlink.
    if cli and sys.platform.startswith('linux') and os.path.realpath(cli) == '/usr/bin/orca':
        return None
    return cli


class Inventory:
    def __init__(self):
        self.unknown = {}
        self.agents = []
        self.uncertain = []
        self.roots = set()

    def run(self, source, argv, timeout=3):
        # Even a failed listing may contain usable rows. Never echo diagnostics,
        # command lines, or the raw payload (Orca includes the last reply).
        try:
            result = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, timeout=timeout)
        except subprocess.TimeoutExpired as exc:
            self.unknown[source] = 'timeout'
            return exc.output
        except FileNotFoundError:
            self.unknown[source] = 'missing'
            return None
        except OSError:
            self.unknown[source] = 'failed'
            return None
        if result.returncode:
            self.unknown[source] = 'failed'
        return result.stdout

    def worktrees(self, repo):
        data = self.run('git', ['git', '-C', repo, 'worktree', 'list', '--porcelain', '-z'])
        if data:
            *records, tail = os.fsdecode(data).split('\0\0')
            if tail:
                self.unknown['git'] = 'truncated'
            for record in records:
                first, *fields = record.split('\0')
                if 'bare' in fields:
                    continue
                try:
                    if not first.startswith('worktree ') or not fields or not fields[0].startswith('HEAD '):
                        raise ValueError
                    self.roots.add(directory(first[len('worktree '):]))
                except ValueError:
                    self.unknown['git'] = 'malformed'
        if not self.roots:
            self.unknown.setdefault('git', 'malformed')
        # The caller supplies a verified checkout root. It still scopes peers if
        # Git failed, but do not invent a Git worktree record for it.
        self.scope = self.roots
        if 'git' in self.unknown:
            self.scope = self.roots | {os.path.realpath(repo)}
        self.labels = {os.path.basename(root).casefold() for root in self.scope}

    def match(self, cwd):
        path = Path(directory(cwd))
        # Walk upwards so the innermost linked worktree wins.
        while str(path) not in self.scope:
            parent = path.parent
            if parent == path:
                return None
            path = parent
        return str(path)

    def rows(self, source, data, worktree=None):
        if data is None:
            return
        try:
            page = json.loads(data)
            if source == 'orca':
                if not isinstance(page, dict) or page.get('ok') is not True:
                    self.unknown[source] = 'failed'
                    return
                page = page['result']
                self_pane = os.getenv('ORCA_PANE_KEY')
            if source == 'claude' and isinstance(page, list):
                page = {'agents': page, 'truncated': False}
            if not isinstance(page, dict):
                raise ValueError
            if source == 'orca' and 'hostScope' in page:
                hosts = page['hostScope']
                if (not isinstance(hosts, dict) or not isinstance(hosts.get('hostIds'), list)
                        or 'local' not in hosts['hostIds']):
                    self.unknown[source] = 'incomplete'
                    self_pane = None  # Keep the rows, but local coverage is in doubt.
            truncated = page.get('truncated', False if source == 'herdr' else None)
            if truncated is not False:
                self.unknown[source] = 'truncated' if truncated is True else 'malformed'
            rows = page['terminals' if source == 'herdr' else 'agents']
            if not isinstance(rows, list):
                raise ValueError
        except (KeyError, ValueError, RecursionError):
            self.unknown.setdefault(source, 'malformed')
            return
        for row in rows:
            try:
                if not isinstance(row, dict):
                    raise ValueError
                if source == 'herdr':
                    self.herdr(row)
                elif source == 'orca':
                    self.orca(row, worktree, self_pane)
                else:
                    identity = text(row['id'])
                    root = self.match(row['cwd'])
                    if root:
                        self.agents.append(dict(source='claude', agent='claude', id=identity,
                                                worktree=root, self=identity == page.get('self_id')))
            except (KeyError, ValueError):
                self.unknown.setdefault(source, 'malformed')

    def herdr(self, row):
        if row['state'] == 'finished':
            return
        if row['state'] != 'live':
            raise ValueError
        address = text(row['address'])
        # Only bare terminal addresses are on this machine. A remote cwd
        # can be byte-for-byte identical to a local one.
        if not re.fullmatch(r't[0-9a-zA-Z]+', address):
            if re.search(r'[:/@]t[0-9a-zA-Z]+$', address):
                return
            raise ValueError
        agent = row['agent']
        status = row.get('status')
        if status is None and agent in (None, 'shell', 'zsh', 'bash', 'fish', 'sh'):
            return
        peer = dict(source='herdr', id=address, agent=text(agent),
                    self=address == os.getenv('HC_TERMINAL_ID'))
        try:
            root = self.match(row['cwd'])
        except (KeyError, ValueError):
            self.unknown['herdr'] = 'malformed'
            root = None
        if not root:
            workspace = text(row['where']).split(' / ', 1)[0].casefold()
            if workspace in self.labels:
                self.uncertain.append(dict(peer, reason='workspace hint only'))
            return
        peer['worktree'] = root
        # done ends a turn, not the live terminal hosting the agent.
        if status in ('working', 'waiting', 'blocked', 'idle', 'done'):
            self.agents.append(dict(peer, status=status))
        else:
            self.uncertain.append(dict(peer, reason='unknown agent status'))
            raise ValueError

    def orca(self, row, root, self_pane):
        repo_id, _, path = text(row['worktreeId']).partition('::')
        if not repo_id or row.get('hostId', 'local') != 'local' or directory(path) != root:
            raise ValueError
        if row['kind'] not in ('chat', 'terminal'):
            raise ValueError
        pane = text(row['paneKey'])
        session = row['orcaSessionId']
        peer = dict(source='orca', id=text(session) if session is not None else None,
                    pane=pane, kind=row['kind'], agent='unknown' if row['agent'] is None else text(row['agent']),
                    worktree=root, self=row['kind'] == 'terminal' and pane == self_pane)
        state = row['state']
        if state in ('working', 'waiting', 'blocked'):
            self.agents.append(dict(peer, status=state))
        elif state == 'done':
            self.uncertain.append(dict(peer, reason='done or asleep'))
        else:
            self.uncertain.append(dict(peer, reason='unknown agent state'))
            raise ValueError

    def scan(self, repo, claude):
        self.worktrees(repo)
        if claude is None:
            self.unknown['claude'] = 'not supplied'
        else:
            self.rows('claude', claude)
        self.rows('herdr', self.run('herdr', ['herdr-core', 'ls', '--json']))
        cli = orca_cli()
        if not cli:
            self.unknown['orca'] = 'missing'
        else:
            # Bound the whole fan-out, not just each individual worktree.
            deadline = time.monotonic() + 5
            for root in sorted(self.scope):
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    self.unknown['orca'] = 'timeout'
                    break
                argv = [cli, 'agent', 'list', '--environment', 'local', '--worktree', 'path:' + root, '--json']
                self.rows('orca', self.run('orca', argv, min(3, remaining)), root)
        live = {peer['worktree'] for peer in self.agents}
        return dict(sources={s: 'unknown' if s in self.unknown else 'ok'
                             for s in ('git', 'claude', 'herdr', 'orca')},
                    unknown=self.unknown, agents=self.agents, uncertain=self.uncertain,
                    worktrees=[dict(path=r, state='live' if r in live else 'stale') for r in sorted(self.roots)])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', default='.', help='verified checkout root (default: current directory)')
    parser.add_argument('--claude', action='store_true', help='read minimized ListAgents JSON from stdin')
    args = parser.parse_args()
    print(json.dumps(Inventory().scan(args.repo, sys.stdin.buffer.read() if args.claude else None)))

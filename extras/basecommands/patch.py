#!/usr/bin/env python3
"""Patch the stock SourceMod basecommands plugin: no sm_execcfg, kick reasons.

usage: patch.py <stock scripting dir> <out dir>

From the stock sources of the SM version being installed (basecommands.sp + basecommands/*.sp):
  * removes sm_execcfg: the include of basecommands/execcfg.sp, RegAdminCmd("sm_execcfg") and the admin-menu item;
  * replaces basecommands/kick.sp with ours (admin-menu kick asks for a reason, see basecommands/kick.sp here);
  * marks the plugin name, so `sm plugins list` shows the patched build.
Every edit must match exactly once; otherwise nothing is written and the exit code is 1 (stock changed, check by hand).
Output: <out dir>/basecommands.sp + <out dir>/basecommands/*.sp, ready for that SM's spcomp.
"""
import os
import re
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUR_KICK = os.path.join(HERE, 'basecommands', 'kick.sp')

# (description, regex for a whole line to drop)
DROP_LINES = [
    ('include execcfg.sp', r'^\s*#include\s+"basecommands/execcfg\.sp"\s*$'),
    ('RegAdminCmd sm_execcfg', r'^\s*RegAdminCmd\(\s*"sm_execcfg".*$'),
    ('admin menu item sm_execcfg', r'^\s*hTopMenu\.AddItem\(\s*"sm_execcfg".*$'),
    ('ParseConfigs() call (execcfg menu list, OnMapStart)', r'^\s*ParseConfigs\(\);\s*$'),
]
NAME_RE = r'(name\s*=\s*")Basic Commands(")'
NAME_NEW = r'\1Basic Commands (no execcfg, kick reasons)\2'
# functions stock basecommands.sp may call from kick.sp; ours must define all that it uses
KICK_API = ['Command_Kick', 'AdminMenu_Kick', 'DisplayKickMenu', 'PerformKick', 'MenuHandler_Kick']


def fail(msg):
    sys.stderr.write('patch.py: ' + msg + '\n')
    sys.exit(1)


def main():
    if len(sys.argv) != 3:
        fail(__doc__.strip().splitlines()[2])
    src, out = sys.argv[1:3]
    main_sp = os.path.join(src, 'basecommands.sp')
    sub = os.path.join(src, 'basecommands')
    if not os.path.isfile(main_sp) or not os.path.isdir(sub):
        fail('no basecommands.sp / basecommands/ in ' + src)

    text = open(main_sp, encoding='utf-8', errors='surrogateescape').read()
    lines = text.splitlines(keepends=True)
    for what, rx in DROP_LINES:
        hits = [i for i, l in enumerate(lines) if re.match(rx, l.rstrip('\r\n'))]
        if len(hits) != 1:
            fail('%s: expected 1 line, found %d' % (what, len(hits)))
        del lines[hits[0]]
    text = ''.join(lines)
    text, n = re.subn(NAME_RE, NAME_NEW, text)
    if n != 1:
        fail('myinfo name "Basic Commands": expected 1, found %d' % n)
    if re.search(r'\bCommand_ExecCfg\b|\bAdminMenu_ExecCFG\b', text):
        fail('basecommands.sp still references the execcfg functions')

    # what basecommands.sp uses from kick.sp must exist in ours
    ours = open(OUR_KICK, encoding='utf-8').read()
    stock_kick = open(os.path.join(sub, 'kick.sp'), encoding='utf-8', errors='surrogateescape').read()
    for fn in KICK_API:
        if re.search(r'\b%s\b' % fn, stock_kick) and re.search(r'\b%s\b' % fn, text) and not re.search(r'\b%s\s*\(' % fn, ours):
            fail('basecommands.sp uses %s, our kick.sp does not define it' % fn)
    for fn in re.findall(r'^\s*(?:public\s+)?(?:void|int|Action|bool)\s+(\w+)\s*\(', stock_kick, re.M):
        if re.search(r'\b%s\b' % fn, text) and not re.search(r'\b%s\s*\(' % fn, ours):
            fail('stock kick.sp function %s is used by basecommands.sp but missing in ours' % fn)

    if os.path.exists(out):
        shutil.rmtree(out)
    shutil.copytree(sub, os.path.join(out, 'basecommands'))
    os.remove(os.path.join(out, 'basecommands', 'execcfg.sp'))
    shutil.copyfile(OUR_KICK, os.path.join(out, 'basecommands', 'kick.sp'))
    with open(os.path.join(out, 'basecommands.sp'), 'w', encoding='utf-8', errors='surrogateescape', newline='') as f:
        f.write(text)
    print('patched -> ' + out)


if __name__ == '__main__':
    main()

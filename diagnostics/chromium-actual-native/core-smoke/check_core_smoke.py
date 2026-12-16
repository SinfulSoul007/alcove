"""Cross-check the native smoke report against its independent HTTP records."""
from collections import Counter
import re
from uuid import UUID


CHECKS = (
    'normal-ready', 'first-rendered', 'native-draft-input', 'navigate-in-tab', 'history-back',
    'history-forward', 'reload-network', 'second-tab', 'closes-selected-tab', 'closes-last-window',
    'app-alive-no-window', 'new-window-command', 'normal-storage-reopened', 'private-storage-initially-empty',
    'private-storage-local', 'normal-storage-unaffected', 'private-owner-retired', 'private-group-reset',
)
COMMANDS = (
    'back', 'forward', 'reload', 'new-tab', 'close-tab', 'close-tab', 'new-window', 'new-private', 'close-tab', 'new-private',
)
PAGES = (
    # step, logical window, accepted incoming cookie, local storage, accepted draft
    ('first', 'initial', ('empty',), 'normal', ('empty',)),
    ('first', 'initial', ('empty',), 'normal', ('k',)),
    ('second', 'initial', ('normal',), 'normal', ('empty',)),
    ('first', 'initial', ('empty', 'normal'), 'normal', ('empty', 'k')),
    ('second', 'initial', ('normal',), 'normal', ('empty',)),
    ('second', 'initial', ('normal',), 'normal', ('empty',)),
    ('extra', 'initial', ('normal',), 'normal', ('empty',)),
    ('normal-read', 'reopened', ('normal',), 'normal', ('empty',)),
    ('private-read', 'private', ('empty',), 'empty', ('empty',)),
    ('private-write', 'private', ('empty',), 'private', ('empty',)),
    ('private-check', 'private', ('private',), 'private', ('empty',)),
    ('normal-after', 'reopened', ('normal',), 'normal', ('empty',)),
    ('private-fresh', 'fresh', ('empty',), 'empty', ('empty',)),
)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def checked_requests(server, origin, token):
    require(server.get('origin') == origin and server.get('token') == token,
            'Owned HTTP records differ from the launched origin or token')
    requests = server['requests']
    require(type(requests) is list and 10 <= len(requests) <= 24
            and [row.get('step') for row in requests[:2]] == ['first', 'second'], 'Unexpected owned HTTP request sequence')
    allowed = {step: cookies for step, _, cookies, _, _ in PAGES[1:]}
    allowed['first'] = ('empty', 'normal')
    retained = {}
    counts = Counter()
    final_steps = []
    for row in requests:
        step, serial, cookie = row['step'], row['serial'], row['cookie']
        require(step in allowed and cookie in allowed[step] and set(row) == {'step', 'serial', 'cookie'},
                'Unexpected owned HTTP request: ' + str(step))
        counts[step] += 1
        require(type(serial) is int and serial == counts[step], 'HTTP step serial is missing or out of order: ' + step)
        if step == 'first':
            require(cookie == ('empty' if serial == 1 else 'normal'), 'First-page cookies did not follow normal ownership')
        if step not in ('first', 'second'):
            final_steps.append(step)
        elif final_steps:
            raise ValueError('Unexpected history request after the initial owned window closed')
        retained[step, serial] = cookie
    require(final_steps == [step for step, _, _, _, _ in PAGES[6:]] and counts['second'] >= 2,
            'Owned HTTP sequence did not establish a reload and all normal/private probes')
    return retained


def check_observations(report, server, pid, origin, token):
    require(type(report.get('pid')) is int and report['pid'] == pid and report.get('token') == token
            and report.get('origin') in (origin, origin + '/') and report.get('productQualified') is False
            and report.get('nativePassed') is True and report.get('error') is None,
            'Native smoke result does not match the launched diagnostic')
    require(all(type(report.get(name)) is int and report[name] == 1 for name in ('draftMouseDeliveries', 'draftKeyDeliveries')),
            'The native draft mouse or keyboard event was missing or repeated')
    checks = report['checks']
    require(type(checks) is list and len(checks) == len(CHECKS)
            and all(set(item) == {'id', 'passed'} and item['id'] == name and item['passed'] is True
                    for item, name in zip(checks, CHECKS)), 'Unexpected or incomplete native smoke assertions')
    keys = report['keys']
    require(len(keys) == len(COMMANDS), 'Unexpected native smoke key count')
    for key, expected in zip(keys, COMMANDS):
        number = key['windowNumber']
        require(key['command'] == expected and key['enabled'] is True
                and type(key.get('deliveries')) is int and key['deliveries'] == 1 and type(number) is int
                and (number == 0 if expected == 'new-window' else number > 0),
                'Native owned key action differs: ' + expected)
    require(len(report.get('pages', [])) == len(PAGES), 'Unexpected native smoke document count')
    requests = checked_requests(server, origin, token)
    owned_groups = {}
    observed = []
    for native, (step, group, cookies, local, drafts) in zip(report['pages'], PAGES):
        native_title = re.fullmatch(
            rf'Alcove Smoke {token} {step} #([1-9][0-9]*) cookie=(empty|normal|private) local=(empty|normal|private) draft=(empty|k)',
            native['title'])
        require(native.get('step') == step and native.get('isPrivate') is (group in ('private', 'fresh'))
                and type(native.get('status')) is int and native['status'] == 200
                and type(native.get('tab')) is int and native['tab'] > 0
                and type(native.get('document')) is int and native['document'] > 0
                and type(native.get('windowNumber')) is int and native['windowNumber'] > 0
                and native_title is not None, 'Missing matching renderer document: ' + step)
        serial, cookie, stored, draft = native_title.groups()
        serial = int(serial)
        require(type(native.get('serial')) is int and native['serial'] == serial and native.get('cookie') == cookie
                and native.get('localStorage') == stored and native.get('draft') == draft
                and cookie in cookies and stored == local and draft in drafts and requests.get((step, serial)) == cookie,
                'Renderer storage or independent HTTP record differs: ' + step)
        owner, profile = UUID(native['owner']), UUID(native['profile'])
        storage = UUID(native['profileDirectory'].removeprefix('Alcove-'))
        require(native['profileDirectory'] == 'Alcove-' + str(storage)
                and (profile == storage) is (group in ('initial', 'reopened')), 'Native storage does not match its scope: ' + step)
        identity = (owner, profile, storage, native['windowNumber'])
        require(owned_groups.setdefault(group, identity) == identity, 'Native owner or profile changed during: ' + step)
        observed.append((native['tab'], native['document'], serial))
    require(len({value[0] for value in owned_groups.values()}) == 4
            and owned_groups['initial'][1:3] == owned_groups['reopened'][1:3]
            and len({owned_groups[group][2] for group in ('initial', 'private', 'fresh')}) == 3,
            'Normal reopen or private parent identity differs')
    initial_window = owned_groups['initial'][3]
    reopened_window = owned_groups['reopened'][3]
    private_window = owned_groups['private'][3]
    require([key['windowNumber'] for key in keys] == [initial_window] * 6 + [0, reopened_window, private_window, reopened_window],
            'Native keys targeted a different window than the renderer observations')
    require(observed[0] == observed[1] and observed[0][2] == observed[2][2] == 1 and observed[5][2] > observed[4][2]
            and all(left[1] < right[1] for left, right in zip(observed[1:5], observed[2:6]))
            and len({value[0] for value in observed[:6]}) == 1
            and observed[6][0] != observed[0][0], 'Draft, history, reload or distinct selected-tab witness differs')
    require(observed[7][0] == observed[11][0] and observed[7][1] < observed[11][1]
            and len({value[0] for value in observed[8:11]}) == 1 and observed[8][1] < observed[9][1] < observed[10][1],
            'Reopened normal or private in-tab navigation differs')

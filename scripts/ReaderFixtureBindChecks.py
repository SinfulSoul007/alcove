#!/usr/bin/env python3
"""Run the actual article fixture against a blocked reverse resolver, offline.

Only the OS socket and reverse resolver are controlled. The fixture's constructor,
stdlib server_bind, HTTP server activation, and port-file publication run normally.
"""
from http.server import HTTPServer
from pathlib import Path
import runpy
import socket
import sys
import tempfile
import threading
from unittest.mock import patch


class OwnedSocket:
    def __init__(self):
        self.bound = None
        self.listening = False

    def setsockopt(self, *args):
        pass

    def bind(self, address):
        self.bound = address
        bound.set()

    def getsockname(self):
        return ('127.0.0.1', 46123)

    def listen(self, backlog):
        self.listening = True

    def close(self):
        pass


source = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).with_name('ReaderFixture.py')
bound, release, finished = threading.Event(), threading.Event(), threading.Event()
lookups, errors, namespace = [], [], {}
owned_socket = OwnedSocket()


def reverse_lookup(name):
    lookups.append(name)
    if not release.wait(3):
        raise RuntimeError('Control did not release its reverse resolver')
    return ('localhost', [], ['127.0.0.1'])


checks = failures = 0


def check(value, label):
    global checks, failures
    checks += 1
    print(('PASS: ' if value else 'FAIL: ') + label)
    failures += not value


with tempfile.TemporaryDirectory(prefix='Alcove.ReaderFixtureBind.') as temporary:
    port = Path(temporary) / 'port'

    def run_fixture():
        try:
            namespace.update(runpy.run_path(str(source)))
        except BaseException as error:
            errors.append(error)
        finally:
            finished.set()

    # No real socket is opened, no DNS lookup occurs, and serve_forever is
    # stopped only after the actual fixture has published its port file.
    with patch.object(socket, 'socket', return_value=owned_socket), \
            patch.object(socket, 'gethostbyaddr', reverse_lookup), \
            patch.object(HTTPServer, 'serve_forever', lambda self: None), \
            patch.object(sys, 'argv', [str(source), str(port)]):
        worker = threading.Thread(target=run_fixture)
        worker.start()
        try:
            assert bound.wait(2), 'Fixture never attempted to bind its socket'
            check(owned_socket.bound == ('127.0.0.1', 0), 'The actual fixture binds strictly to ephemeral IPv4 loopback')
            completed_without_resolution = finished.wait(0.5)
            check(completed_without_resolution and port.exists() and port.read_text() == '46123',
                  'The actual fixture publishes its bound port while reverse resolution is blocked')
            check(not lookups, 'Starting the loopback article fixture never requests reverse resolution')
        finally:
            release.set()
            worker.join(4)
        assert not worker.is_alive(), 'Fixture did not finish after resolver release'
        assert not errors, errors
        server = namespace['server']
        check(server.server_name == 'localhost' and server.server_port == 46123,
              'HTTP server metadata retains a deterministic local name and its bound port')
        check(owned_socket.listening, 'The actual stdlib constructor still activates the bound server')

print(f'Reader fixture bind checks: {checks} checked, {failures} failed; no sockets opened or DNS queried')
raise SystemExit(1 if failures else 0)

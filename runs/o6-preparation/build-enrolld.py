#!/usr/bin/env python3
"""Apply the O6 listener allowlist to a disposable copy of cmd/enrolld/main.go."""
import sys
from pathlib import Path

path = Path(sys.argv[1])
source = path.read_text()
changes = {
    '\t"net/http"\n': '\t"net"\n\t"net/http"\n\t"net/netip"\n\t"strings"\n',
    '\tflag.Parse()\n': '''\tallowPeers := flag.String("allow-peers", "", "comma-separated allowed peer IPs (O6)")
\tflag.Parse()
''',
    '\tif err := srv.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {': '''\tvar errServe error
\tif *allowPeers == "" {
\t\terrServe = srv.ListenAndServe()
\t} else {
\t\tln, err := net.Listen("tcp4", cfg.Addr)
\t\tif err != nil {
\t\t\tlog.Fatal(err)
\t\t}
\t\tallowed := make(map[netip.Addr]bool)
\t\tfor _, peer := range strings.Split(*allowPeers, ",") {
\t\t\tallowed[netip.MustParseAddr(peer)] = true
\t\t}
\t\terrServe = srv.Serve(peerListener{Listener: ln, allowed: allowed})
\t}
\tif err := errServe; !errors.Is(err, http.ErrServerClosed) {''',
    'func newServer(': '''type peerListener struct {
\tnet.Listener
\tallowed map[netip.Addr]bool
}

func (l peerListener) Accept() (net.Conn, error) {
\tfor {
\t\tc, err := l.Listener.Accept()
\t\tif err != nil {
\t\t\treturn nil, err
\t\t}
\t\tif l.allowed[c.RemoteAddr().(*net.TCPAddr).AddrPort().Addr().Unmap()] {
\t\t\treturn c, nil
\t\t}
\t\tc.Close()
\t}
}

func newServer(''',
}
for old, new in changes.items():
    if source.count(old) != 1:
        raise SystemExit(f"unexpected baseline source: {old}")
    source = source.replace(old, new)
path.write_text(source)

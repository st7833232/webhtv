#!/bin/bash
# Serves the stage-0 test configuration over HTTPS on 127.0.0.1:8443 for the Simulator (W-338):
#   /w338.json              the sample site (csp_W338Sample, ./jar/w338-sample.jar) plus one empty
#                           CMS site: a configuration with only spider sites is refused (ConfigLoader.validate)
#   /jar/w338-sample.jar    the sample DEX JAR
#   /site/*.json            the fake site the sample spider reads
# Spider JARs are only fetched over same-origin HTTPS, so this uses a throwaway CA. Trust it once:
#   xcrun simctl keychain <udid> add-root-cert "$W338_WORK/srv-ca/ca.pem"
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${W338_WORK:-$HOME/.cache/w338}"
CA="$WORK/srv-ca"; ROOT="$WORK/srv"
if [ ! -f "$CA/server.pem" ]; then
  mkdir -p "$CA" && cd "$CA"
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=W338 test CA" -keyout ca.key -out ca.pem \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign
  openssl req -newkey rsa:2048 -nodes -subj "/CN=127.0.0.1" -keyout server.key -out server.csr
  printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\nextendedKeyUsage=serverAuth\n' > ext.cnf
  openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 -extfile ext.cnf -out server.crt
  cat server.crt server.key > server.pem
fi
rm -rf "$ROOT" && mkdir -p "$ROOT/jar" "$ROOT/site"
cp "$HERE/w338-sample.jar" "$ROOT/jar/"
cp "$HERE"/server/*.json "$ROOT/site/"
cat > "$ROOT/w338.json" <<JSON
{"sites":[{"key":"cms","name":"空採集站","type":1,"api":"https://127.0.0.1:8443/cms/"},{"key":"w338","name":"W338 自有樣本","type":3,"api":"csp_W338Sample","jar":"./jar/w338-sample.jar","ext":"https://127.0.0.1:8443/site","searchable":1,"quickSearch":1,"filterable":0}]}
JSON
cd "$ROOT"
exec python3 -c '
import http.server, ssl, sys
server = http.server.ThreadingHTTPServer(("127.0.0.1", 8443), http.server.SimpleHTTPRequestHandler)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(sys.argv[1])
server.socket = ctx.wrap_socket(server.socket, server_side=True)
print("serving https://127.0.0.1:8443/w338.json", flush=True); server.serve_forever()
' "$CA/server.pem"

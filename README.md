# TeslaMirror
Tesla Mirror for iOS

Run a compatible HTTPS relay and its Cloudflare Tunnel, then paste the tunnel's
HTTPS origin into the app. Keep the app open while starting the broadcast so
the extension can read the URL from its loopback settings server. Open the same
HTTPS URL in the Tesla browser.

The relay must serve `WebViewer/index.html` and its JavaScript assets at the
origin, accept Annex-B H.264 binary WebSocket messages at `/publish`, and
forward them to viewer WebSockets at `/ws`. The relay is not included in this
project. The stream is public and unauthenticated: anyone who can access the
relay may be able to view it.

The viewer uses WebCodecs when available, falling back to Broadway otherwise.
The video fits within 800x450 (450x800 in portrait), at up to 15 fps.
Latency and broadcast-extension memory use must be measured on the target
iPhone and Tesla browser.

# TeslaMirror
Tesla Mirror for iOS

The HTTP viewer uses Broadway's bundled JavaScript decoder when WebCodecs is
unavailable. If decoding falls behind, the viewer skips frames until the next
keyframe (up to approximately 1.5 seconds) to avoid accumulating latency.
Actual latency and broadcast-extension memory use depend on the devices and
should be measured on the target iPhone and Tesla browser.

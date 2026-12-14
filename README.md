# TeslaMirror
Tesla Mirror for iOS

The HTTP viewer uses Broadway's bundled JavaScript decoder when WebCodecs is
unavailable. The video fits within 800x450 (450x800 in portrait), with a
maximum frame rate of 15 fps; the actual rate may be lower. If
decoding falls behind, the viewer skips frames until the next keyframe
(approximately one second) to avoid accumulating latency.
Actual latency and broadcast-extension memory use depend on the devices and
should be measured on the target iPhone and Tesla browser.

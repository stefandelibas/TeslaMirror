# TeslaMirror
Tesla Mirror for iOS

Open the app and allow Local Network access when prompted. If the Tesla browser
cannot connect, check the `LocalStreamServer` messages in the iPhone's Console
for the listener state. The stream is not authenticated; devices that can
reach the listener can view the screen.

The HTTP viewer uses Broadway's bundled JavaScript decoder when WebCodecs is
unavailable. The video fits within 800x450 (450x800 in portrait), with a
maximum frame rate of 15 fps; the actual rate may be lower. If
decoding falls behind, the viewer skips frames until the next keyframe
(approximately one second) to avoid accumulating latency.
Actual latency and broadcast-extension memory use depend on the devices and
should be measured on the target iPhone and Tesla browser.

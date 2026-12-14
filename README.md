# TeslaMirror
Tesla Mirror for iOS

Open the app and allow Local Network access when prompted. If the Tesla browser
cannot connect, check the `LocalStreamServer` messages in the iPhone's Console
for the listener state. The stream is not authenticated; devices that can
reach the listener can view the screen.

The server attempts to listen on all IPv4 interfaces and separately on
`bridge100`, if available. It supports up to four concurrent connections;
slow streaming clients skip frames until the next keyframe.

The HTTP viewer uses Broadway's bundled JavaScript decoder when WebCodecs is
unavailable. The video fits within 800x450 (450x800 in portrait), with a
maximum frame rate of 15 fps; the actual rate may be lower. If
decoding falls behind, the viewer skips frames until the next keyframe
(approximately one second) to avoid accumulating latency.
Actual latency and broadcast-extension memory use depend on the devices and
should be measured on the target iPhone and Tesla browser.

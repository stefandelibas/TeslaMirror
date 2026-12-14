# TeslaMirror
Tesla Mirror for iOS

The HTTP viewer uses Broadway's bundled JavaScript decoder when WebCodecs is
unavailable. Select a maximum frame rate from 1 to 30 fps before starting a
broadcast; the default is 15 fps. The actual frame rate may be lower. If
decoding falls behind, the viewer skips frames until the next keyframe
(approximately one second) to avoid accumulating latency.
Actual latency and broadcast-extension memory use depend on the devices and
should be measured on the target iPhone and Tesla browser.

The app and broadcast extension share settings through the App Group
`group.com.local.teslamirror`. Configure this group for both identifiers when
signing or re-signing the IPA. A change to the frame rate takes effect on the
next broadcast.

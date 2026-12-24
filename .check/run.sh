set -e
P=/tmp/stand; rm -rf $P; mkdir -p $P/Sources/flood $P/Tests; R=$PWD
cp -R $R/Sources/LoomAudioPayload $R/Sources/LoomWireBytes $P/Sources/; cp -R $R/Tests/LoomAudioPayloadTests $P/Tests/
cp $R/.check/flood.swift $P/Sources/flood/main.swift; cp $R/Tests/LoomAudioPayloadTests/VorbisBuilder.swift $P/Sources/flood/
cat > $P/Package.swift <<'X'
// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "stand", targets: [
    .target(name: "LoomWireBytes"), .target(name: "LoomAudioPayload", dependencies: ["LoomWireBytes"]),
    .executableTarget(name: "flood", dependencies: ["LoomAudioPayload"]),
    .testTarget(name: "LoomAudioPayloadTests", dependencies: ["LoomAudioPayload"]),
])
X
cd $P; swift test; swift build -c release --product flood
for m in empty one; do echo "== $m"; .build/release/flood /tmp/$m $m; .build/release/flood /tmp/$m read; done

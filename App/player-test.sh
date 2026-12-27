#!/bin/bash
# Shows what Apple's player accepts on this Mac. Makes short test videos with ffmpeg and removes them again.
# Usage: ./player-test.sh
set -e
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
make() { # name, then the options of ffmpeg
    name=$1; shift
    ffmpeg -nostdin -loglevel error -y -f lavfi -i testsrc2=s=1280x720:r=24:d=2 -f lavfi -i sine=d=2 "$@" -strict -2 "$name" 2>/dev/null || { rm -f "$name"; echo "$name could not be made with this ffmpeg"; }
}
h264="-c:v libx264 -pix_fmt yuv420p" h265="-c:v libx265 -pix_fmt yuv420p10le -x265-params log-level=none"
make "HEVC hvc1.mp4" $h265 -tag:v hvc1 -c:a aac
make "HEVC hev1.mp4" $h265 -tag:v hev1 -c:a aac
make "H264 8 bit.mp4" $h264 -c:a aac
make "H264 10 bit.mp4" -c:v libx264 -pix_fmt yuv420p10le -c:a aac
make "AV1.mp4" -c:v libsvtav1 -c:a aac
make "MPEG-2.mp4" -c:v mpeg2video -pix_fmt yuv420p -c:a aac
make "MKV.mkv" $h264 -c:a aac
for sound in alac ac3 eac3 flac libopus libmp3lame dca truehd; do make "Sound $sound.mp4" $h264 -c:a $sound; done
cat > test.swift <<'E'
import AVFoundation
let done = DispatchSemaphore(value: 0)
Task.detached {
    for path in CommandLine.arguments.dropFirst() {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path)), tracks = (try? await asset.load(.tracks)) ?? []
        func plays(_ type: AVMediaType) async -> String {
            for track in tracks where track.mediaType == type { if (try? await track.load(.isPlayable)) == true { return "yes" } }
            return "NO"
        }
        let (picture, sound) = (await plays(.video), await plays(.audio))
        print((path as NSString).lastPathComponent.padding(toLength: 24, withPad: " ", startingAt: 0), "picture \(picture)   sound \(sound)")
    }
    done.signal()
}
done.wait()
E
echo "$(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion)"
swiftc test.swift -o test 2>/dev/null
./test *.mp4 *.mkv

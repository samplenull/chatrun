#!/bin/bash
# Export the actual shader frames, separate from app screenshots or screen recording.
set -euo pipefail
cd "$(dirname "$0")/../.."
{
  cat macos/ChatRun/Sources/ChatRun/Aurora.swift
  cat <<'SWIFT'
import ImageIO

guard let flight = try Aurora.bake() else { fatalError("Metal unavailable") }
print("GPU compute ms", flight.gpuMS)
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let gif = CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString,
                                          flight.images.count, nil)!
CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary:
    [kCGImagePropertyGIFLoopCount: 2]] as CFDictionary)
for frame in flight.images {
    let context = CGContext(data: nil, width: frame.width, height: frame.height, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let rect = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
    context.setFillColor(red: 0.063, green: 0.094, blue: 0.129, alpha: 1)
    context.fill(rect)
    context.setAlpha(0.88)
    context.draw(frame, in: rect)
    CGImageDestinationAddImage(gif, context.makeImage()!, [kCGImagePropertyGIFDictionary:
        [kCGImagePropertyGIFDelayTime: 0.04]] as CFDictionary)
}
precondition(CGImageDestinationFinalize(gif))
SWIFT
} | swift -D MOTION_LAB - "${1:-/tmp/chatrun-ribbon.gif}"

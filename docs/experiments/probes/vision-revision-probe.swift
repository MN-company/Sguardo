import Vision
import AppKit
// API-contract probe on a blank image: revisions accepted, no accuracy or latency claim.
let cg = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
cg.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
let blank = cg.makeImage()!
for rev in 1...4 {
    let r = VNDetectFaceLandmarksRequest(); r.revision = rev
    do { try VNImageRequestHandler(cgImage: blank, orientation: .up).perform([r])
        print("landmarks rev \(rev): accepted; default=\(VNDetectFaceLandmarksRequest.defaultRevision) supported=\(VNDetectFaceLandmarksRequest.supportedRevisions).filter { $0 != 0 }.sorted())")
    } catch { print("landmarks rev \(rev): error \(error.localizedDescription)") }
}
let q = VNDetectFaceRectanglesRequest()
do { try VNImageRequestHandler(cgImage: blank, orientation: .up).perform([q])
    print("rectangles: accepted; default=\(VNDetectFaceRectanglesRequest.defaultRevision) supported=\(VNDetectFaceRectanglesRequest.supportedRevisions).filter { $0 != 0 }.sorted()) results=\(q.results?.count ?? -1)")
} catch { print("rectangles: error \(error.localizedDescription)") }
// Does the landmarks request accept inputFaceObservations from a rectangles request (the documented 2-step)?
print("landmarks inputFaceObservations type:", type(of: VNDetectFaceLandmarksRequest().inputFaceObservations ?? []))

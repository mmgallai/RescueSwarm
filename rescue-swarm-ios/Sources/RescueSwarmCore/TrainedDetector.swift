import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import ImageIO

public enum InferenceMode: String, Codable, CaseIterable, Sendable {
    case original, trained, filtered
    public var title: String {
        switch self {
        case .original: return "Original YOLO (whole image)"
        case .trained: return "Trained YOLO (16 crops)"
        case .filtered: return "Trained YOLO + decision filter"
        }
    }
}

public struct PatchRect: Equatable {
    public let x: Int, y: Int, width: Int, height: Int
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

public enum PatchGeometry {
    public static func grid(width: Int, height: Int, overlap: Bool = false) -> [PatchRect] {
        guard width >= 4, height >= 4 else { return [] }
        let dx = overlap ? Int((Double(width) / 40).rounded(.toNearestOrEven)) : 0
        let dy = overlap ? Int((Double(height) / 40).rounded(.toNearestOrEven)) : 0
        return (0..<16).map { i in
            let x = max(0, (i % 4) * width / 4 - dx), y = max(0, (i / 4) * height / 4 - dy)
            let right = min(width, (i % 4 + 1) * width / 4 + dx)
            let bottom = min(height, (i / 4 + 1) * height / 4 + dy)
            return PatchRect(x: x, y: y, width: right - x, height: bottom - y)
        }
    }

    // Invalid scores fail open. Ranking controls execution, not NMS tie order.
    public static func kept(scores: [Double], cutoff: Double) -> [Int] {
        guard scores.count == 16, cutoff.isFinite, scores.allSatisfy(\.isFinite) else { return Array(0..<16) }
        return scores.indices.filter { scores[$0] >= cutoff }.sorted {
            scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1]
        }
    }

    public static func nms(_ detections: [Detection], iou: Double = 0.5) -> [Detection] {
        let sorted = detections.enumerated().sorted {
            $0.element.confidence == $1.element.confidence ? $0.offset < $1.offset : $0.element.confidence > $1.element.confidence
        }.map(\.element)
        var kept: [Detection] = []
        for detection in sorted {
            let a = detection.box_xyxy
            if kept.allSatisfy({ other in
                let b = other.box_xyxy
                let intersection = max(0, min(a[2], b[2]) - max(a[0], b[0])) * max(0, min(a[3], b[3]) - max(a[1], b[1]))
                let union = (a[2]-a[0])*(a[3]-a[1]) + (b[2]-b[0])*(b[3]-b[1]) - intersection
                return union <= 0 || intersection / union <= iou
            }) { kept.append(detection) }
        }
        return kept
    }
}

/// Matches the trained filter's separable antialiased bicubic transform. Quantize
/// after EACH axis, black-pad, then normalize. No Core Graphics resize for the gate.
public enum DecisionPreparation {
    private static func cubic(_ value: Float) -> Float {
        let x = abs(value)
        if x < 1 { return ((1.5 * x - 2.5) * x) * x + 1 }
        if x < 2 { return ((-0.5 * x + 2.5) * x - 4) * x + 2 }
        return 0
    }
    private static func weights(from source: Int, to target: Int) -> [[(Int, Float)]] {
        let scale = Float(source) / Float(target), support = 2 * max(1, scale)
        return (0..<target).map { i in
            let center = scale * (Float(i) + 0.5)
            let lower = max(0, Int(center - support + 0.5))
            let upper = min(source, Int(center + support + 0.5))
            let entries = (lower..<upper).map { j in (j, cubic((Float(j) - center + 0.5) / max(1, scale))) }
            let sum = entries.reduce(Float(0)) { $0 + $1.1 }
            return entries.map { ($0.0, $0.1 / sum) }
        }
    }
    public static func tensor(rgb: [UInt8], width: Int, height: Int, rect: PatchRect) throws -> MLMultiArray {
        try tensor(pixels: rgb, bytesPerPixel: 3, width: width, height: height, rect: rect)
    }

    static func tensor(pixels: [UInt8], bytesPerPixel: Int, width: Int, height: Int, rect: PatchRect) throws -> MLMultiArray {
        guard bytesPerPixel == 3 || bytesPerPixel == 4,
              width > 0, height > 0, pixels.count == width * height * bytesPerPixel,
              rect.x >= 0, rect.y >= 0, rect.width > 0, rect.height > 0,
              rect.x + rect.width <= width, rect.y + rect.height <= height else { throw DetectorError.undecodableImage }
        let size = 224
        let scale = min(Double(size) / Double(rect.width), Double(size) / Double(rect.height))
        let rw = max(1, Int((Double(rect.width) * scale).rounded(.toNearestOrEven)))
        let rh = max(1, Int((Double(rect.height) * scale).rounded(.toNearestOrEven)))
        let left = Int((Double(size - rw) / 2).rounded(.toNearestOrEven))
        let top = Int((Double(size - rh) / 2).rounded(.toNearestOrEven))
        let wx = weights(from: rect.width, to: rw), wy = weights(from: rect.height, to: rh)
        var horizontal = [Float](repeating: 0, count: rect.height * rw * 3)
        // Apply each coefficient to the three adjacent color samples in one pass.
        for y in 0..<rect.height {
            let sourceRow = ((y + rect.y) * width + rect.x) * bytesPerPixel
            for x in 0..<rw {
                var red: Float = 0, green: Float = 0, blue: Float = 0
                for (j, weight) in wx[x] {
                    let offset = sourceRow + j * bytesPerPixel
                    red += Float(pixels[offset]) * weight
                    green += Float(pixels[offset + 1]) * weight
                    blue += Float(pixels[offset + 2]) * weight
                }
                let offset = (y * rw + x) * 3
                horizontal[offset] = min(255, max(0, red)).rounded(.toNearestOrEven)
                horizontal[offset + 1] = min(255, max(0, green)).rounded(.toNearestOrEven)
                horizontal[offset + 2] = min(255, max(0, blue)).rounded(.toNearestOrEven)
            }
        }
        let array = try MLMultiArray(shape: [1, 3, 224, 224], dataType: .float32)
        let p = array.dataPointer.assumingMemoryBound(to: Float.self)
        let mean: [Float] = [0.485, 0.456, 0.406], std: [Float] = [0.229, 0.224, 0.225]
        for c in 0..<3 {
            for i in 0..<(size * size) { p[c * size * size + i] = -mean[c] / std[c] }
            for y in 0..<rh { for x in 0..<rw {
                var sum: Float = 0
                for (j, weight) in wy[y] { sum += horizontal[(j * rw + x) * 3 + c] * weight }
                let pixel = min(255, max(0, sum)).rounded(.toNearestOrEven)
                p[c * size * size + (y + top) * size + x + left] = (pixel / 255 - mean[c]) / std[c]
            } }
        }
        return array
    }
}

public struct PipelineMetrics: Codable {
    public var mode: String
    public var total_patches: Int
    public var kept_patches: [Int]
    public var decision_scores: [Double]?
    public var decision_ms: Double
    public var yolo_ms: Double
    public var decode_ms: Double
    public var decision_fallback: String?
    public var decision_rgb_ms: Double?
    public var decision_tensor_ms: Double?
    public var decision_prediction_ms: Double?
    public var worker_debug_assertions: Bool?
}

/// One serial inference pipeline per worker. Models are immutable after loading.
/// Each retained crop is processed separately to bound phone memory use.
public final class InferencePipeline: @unchecked Sendable {
    public static let cutoff = -2.9621854291687013
    public static let confidence = 0.2193603515625
    public static let yoloSHA = "321b3164ad4c94005345bfd716997e2e5741d6dfb6687dabd156080e1cec47ae"
    public static let decisionSHA = "238ca7da8fb1c9c111b8f88b614bcbf4c86635fbfd4e952c436089a93124a1b9"
    public let mode: InferenceMode
    let detector: PersonDetector
    let decision: MLModel?
    public init(mode: InferenceMode, detector: PersonDetector, decision: MLModel? = nil) {
        self.mode = mode; self.detector = detector; self.decision = decision
    }
    public static func load(mode: InferenceMode, bundle: Bundle = .main) async throws -> InferencePipeline {
        guard let url = bundle.url(forResource: mode == .original ? "YOLO26n" : "YOLO26nD85", withExtension: "mlmodelc")
        else { throw CocoaError(.fileNoSuchFile) }
        let detector = try await PersonDetector.load(from: url)
        var gate: MLModel?
        if mode == .filtered {
            guard let gateURL = bundle.url(forResource: "DecisionD90", withExtension: "mlmodelc") else { throw CocoaError(.fileNoSuchFile) }
            let config = MLModelConfiguration(); config.computeUnits = .all
            gate = try MLModel(contentsOf: gateURL, configuration: config)
        }
        return InferencePipeline(mode: mode, detector: detector, decision: gate)
    }

    public func process(_ data: Data, task: Int, attempt: Int, imageID: String) -> Message {
        if mode == .original { return DetectionWorker.process(data, task: task, attempt: attempt, imageID: imageID, detector: detector) }
        let started = DispatchTime.now().uptimeNanoseconds
        func elapsed(_ from: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - from) / 1_000_000 }
        var result = Message(type: "result")
        result.task_id = task; result.attempt_id = attempt; result.image_id = imageID
        result.detector = "yolo26n-d85"; result.synthetic = false
        var config = DetectorConfig(model: "yolo26n-d85", imgsz: 640, conf: Self.confidence, runtime: "coreml")
        config.pipeline = mode.rawValue; config.checkpoint_sha256 = Self.yoloSHA
        config.tile_overlap = 0.1; config.nms_iou = 0.5
        if mode == .filtered { config.decision_checkpoint_sha256 = Self.decisionSHA; config.decision_cutoff = Self.cutoff }
        result.detector_config = config
        do {
            try Task.checkCancellation()
            let image = try Self.upright(data)
            let width = image.width, height = image.height
            // Tiny fixture images have no valid 4x4 split. Keep the entire image.
            let grid = PatchGeometry.grid(width: width, height: height)
            let crops = grid.isEmpty ? [PatchRect(x: 0, y: 0, width: width, height: height)] : PatchGeometry.grid(width: width, height: height, overlap: true)
            var metrics = PipelineMetrics(mode: mode.rawValue, total_patches: crops.count,
                kept_patches: Array(crops.indices), decision_scores: nil, decision_ms: 0, yolo_ms: 0, decode_ms: elapsed(started))
            var order = Array(crops.indices)
            if mode == .filtered && !grid.isEmpty {
                let began = DispatchTime.now().uptimeNanoseconds
                do {
                    guard let decision else { throw DetectorError.missingModelOutput("Decision model not loaded") }
                    metrics.worker_debug_assertions = _isDebugAssertConfiguration()
                    let rgbStart = DispatchTime.now().uptimeNanoseconds
                    let rgba = try Self.rgba(image)
                    metrics.decision_rgb_ms = elapsed(rgbStart)
                    var tensorMS = 0.0
                    var predictionMS = 0.0
                    var scores: [Double] = []
                    for rect in grid {
                        try Task.checkCancellation()
                        let tensorStart = DispatchTime.now().uptimeNanoseconds
                        let tensor = try DecisionPreparation.tensor(pixels: rgba, bytesPerPixel: 4, width: width, height: height, rect: rect)
                        tensorMS += elapsed(tensorStart)
                        let input = try MLDictionaryFeatureProvider(dictionary: ["pixels": MLFeatureValue(multiArray: tensor)])
                        let predictionStart = DispatchTime.now().uptimeNanoseconds
                        let output = try decision.prediction(from: input)
                        predictionMS += elapsed(predictionStart)
                        guard let score = output.featureValue(for: "score")?.multiArrayValue?[0].doubleValue, score.isFinite else {
                            throw DetectorError.missingModelOutput("Finite decision score")
                        }
                        scores.append(score)
                    }
                    metrics.decision_tensor_ms = tensorMS
                    metrics.decision_prediction_ms = predictionMS
                    metrics.decision_scores = scores
                    order = PatchGeometry.kept(scores: scores, cutoff: Self.cutoff)
                } catch { metrics.decision_fallback = String(describing: error) } // Keep every crop on gate failure.
                metrics.decision_ms = elapsed(began)
            }
            metrics.kept_patches = order
            try Task.checkCancellation()
            let yoloStart = DispatchTime.now().uptimeNanoseconds
            var byPatch: [Int: [Detection]] = [:]
            for i in order {
                try Task.checkCancellation()
                byPatch[i] = try autoreleasepool {
                    let rect = crops[i]
                    guard let crop = image.cropping(to: rect.cgRect) else { throw DetectorError.undecodableImage }
                    let box = Letterbox.fit(width: rect.width, height: rect.height, size: 640)
                    let buffer = try ImagePreparation.letterboxedBuffer(crop, box)
                    let input = try MLDictionaryFeatureProvider(dictionary: [
                        "image": MLFeatureValue(pixelBuffer: buffer), "iouThreshold": MLFeatureValue(double: 0.5),
                        "confidenceThreshold": MLFeatureValue(double: 0.21923828125)])
                    let output = try detector.model.prediction(from: input)
                    guard let coords = output.featureValue(for: "coordinates")?.multiArrayValue,
                          let scores = output.featureValue(for: "confidence")?.multiArrayValue else { throw DetectorError.missingModelOutput("YOLO boxes") }
                    return OutputDecoding.decode(OutputDecoding.rows(from: ModelOutput(coordinates: coords, confidence: scores)),
                        letterbox: box, originalWidth: rect.width, originalHeight: rect.height, confidenceThreshold: Self.confidence).map {
                            Detection(label: $0.label, confidence: $0.confidence, box_xyxy: [
                                $0.box_xyxy[0] + Double(rect.x), $0.box_xyxy[1] + Double(rect.y),
                                $0.box_xyxy[2] + Double(rect.x), $0.box_xyxy[3] + Double(rect.y)])
                        }
                }
            }
            // Preserve original grid order for equal-confidence NMS ties despite ranked execution.
            result.detections = PatchGeometry.nms(crops.indices.flatMap { byPatch[$0] ?? [] })
            metrics.yolo_ms = elapsed(yoloStart); result.pipeline_metrics = metrics
            result.image_size = ImageSize(width: width, height: height); result.status = "success"
        } catch { result.status = "failure"; result.error = String(describing: error); result.detections = [] }
        result.processing_ms = elapsed(started)
        return result
    }

    static func upright(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 16384, height <= 16384, width * height <= 48_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height), kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw DetectorError.undecodableImage }
        return image
    }
    static func rgba(_ image: CGImage) throws -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ok = rgba.withUnsafeMutableBytes { data -> Bool in
            guard let context = CGContext(data: data.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)); return true
        }
        guard ok else { throw DetectorError.pixelBufferUnavailable }
        return rgba
    }

    static func rgb(_ image: CGImage) throws -> [UInt8] {
        let rgba = try rgba(image)
        var rgb = [UInt8](repeating: 0, count: image.width * image.height * 3)
        for i in 0..<(image.width * image.height) { for c in 0..<3 { rgb[i * 3 + c] = rgba[i * 4 + c] } }
        return rgb
    }
}

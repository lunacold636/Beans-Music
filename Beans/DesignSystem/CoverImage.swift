import SwiftUI
import ImageIO

// MARK: - 封面图

private actor RemoteCoverInFlightStore {
    private var tasks: [String: Task<UIImage?, Never>] = [:]

    func task(for key: String, create: @escaping @Sendable () -> Task<UIImage?, Never>) -> Task<UIImage?, Never> {
        if let existing = tasks[key] {
            return existing
        }
        let task = create()
        tasks[key] = task
        return task
    }

    func remove(for key: String) {
        tasks.removeValue(forKey: key)
    }
}

enum RemoteCoverCache {
    static let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 250
        cache.totalCostLimit = 80 * 1024 * 1024
        return cache
    }()

    private static let inFlight = RemoteCoverInFlightStore()

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 256 * 1024 * 1024
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config)
    }()

    static func bucketPixels(for pointSize: CGFloat) -> Int {
        let px = Int((pointSize * 3).rounded(.up))
        if px <= 180 { return 180 }
        if px <= 480 { return 480 }
        return 1080
    }

    private static func cacheKey(for url: URL, maxPixelSize: Int) -> String {
        "\(url.absoluteString)#\(maxPixelSize)"
    }

    static func cachedImage(for url: URL?, targetPointSize: CGFloat = 120) -> UIImage? {
        guard let url else { return nil }
        let bucket = bucketPixels(for: targetPointSize)
        if let exact = memory.object(forKey: cacheKey(for: url, maxPixelSize: bucket) as NSString) {
            return exact
        }
        // 小尺寸视图可复用已缓存的更大分辨率版本，避免重复拉取
        for larger in [480, 1080] where larger > bucket {
            if let hit = memory.object(forKey: cacheKey(for: url, maxPixelSize: larger) as NSString) {
                return hit
            }
        }
        return nil
    }

    static func loadImage(from url: URL, targetPointSize: CGFloat = 120) async -> UIImage? {
        if let cached = cachedImage(for: url, targetPointSize: targetPointSize) {
            return cached
        }
        let maxPixels = bucketPixels(for: targetPointSize)
        let key = cacheKey(for: url, maxPixelSize: maxPixels)
        let task = await inFlight.task(for: key) {
            Task.detached(priority: .utility) { () -> UIImage? in
                defer {
                    Task { await inFlight.remove(for: key) }
                }
                var request = URLRequest(url: url)
                request.cachePolicy = .returnCacheDataElseLoad
                request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
                request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

                for attempt in 0..<2 {
                    do {
                        let (data, response) = try await session.data(for: request)
                        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                            if attempt == 0 {
                                try? await Task.sleep(nanoseconds: 250_000_000)
                                continue
                            }
                            return nil
                        }
                        if let decodedImage = RemoteCoverCache.downsampled(data: data, maxPixelSize: maxPixels) {
                            let cost = decodedImage.cgImage.map { $0.bytesPerRow * $0.height } ?? (maxPixels * maxPixels * 4)
                            memory.setObject(decodedImage, forKey: key as NSString, cost: cost)
                            return decodedImage
                        }
                        return nil
                    } catch {
                        if (error as? URLError)?.code == .cancelled {
                            return nil
                        }
                        if attempt == 0 {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            continue
                        }
                        return nil
                    }
                }
                return nil
            }
        }
        return await task.value
    }

    /// 使用 ImageIO 按目标像素尺寸直接下采样解码，显著降低长列表封面内存占用与 OOM 风险
    static func downsampled(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) {
            let downsampleOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) {
                return UIImage(cgImage: cgImage)
            }
        }
        guard let raw = UIImage(data: data) else { return nil }
        return raw.preparingForDisplay() ?? raw
    }
}

struct CoverImage: View {
    let url: URL?
    var size: CGFloat
    var cornerRadius: CGFloat = 12
    /// 封面未加载时的提示文字（播放器大封面用：等待开始播放）；nil 显示中性图标
    var emptyHint: String? = nil

    @State private var loadedImage: UIImage?
    @State private var isLoading = false

    // 布局尺寸完全由外层固定容器决定；图片只放在 overlay 中渲染，
    // 图片加载完成与否都不会改变任何布局尺寸（根治"封面加载后错乱"）。
    var body: some View {
        let displayImage = loadedImage ?? RemoteCoverCache.cachedImage(for: url, targetPointSize: size)
        // 用单个 clipShape 实现圆角，避免多层蒙版在长列表滚动时造成大量离屏合成。
        Color.beansGlassFill
            .frame(width: size, height: size)
            .overlay {
                if let displayImage {
                    Image(uiImage: displayImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                } else if url == nil || !isLoading {
                    placeholderIcon
                } else {
                    ZStack {
                        placeholderIcon
                        ProgressView().tint(Color.beansAmber)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .task(id: "\(url?.absoluteString ?? "")#\(RemoteCoverCache.bucketPixels(for: size))") {
                guard let url else {
                    loadedImage = nil
                    isLoading = false
                    return
                }
                if let cached = RemoteCoverCache.cachedImage(for: url, targetPointSize: size) {
                    loadedImage = cached
                    isLoading = false
                    return
                }
                loadedImage = nil
                isLoading = true
                let image = await RemoteCoverCache.loadImage(from: url, targetPointSize: size)
                if !Task.isCancelled {
                    loadedImage = image
                    isLoading = false
                }
            }
    }

    private var placeholderIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.beansGlassFill)
            if let emptyHint {
                Text(emptyHint)
                    .font(BeansFont.appFont(max(11, min(size * 0.09, 15)), .medium))
                    .foregroundStyle(Color.beansComment)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
            } else {
                // 中性等待图标（不再使用音乐音符）
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.28, weight: .medium))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .frame(width: size, height: size)
    }
}
